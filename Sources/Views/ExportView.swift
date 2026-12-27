import SwiftUI
import Observation
import UIKit
import AVFoundation

// MARK: - 画質のプリセット

/// 書き出し画面で選ぶ画質。比率は編集画面と新規作成で決めるので、ここでは変えない
fileprivate enum ExportViewPreset: String, CaseIterable, Identifiable {
    case sns, uhd4k, light

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sns: return String(localized: "SNS")
        case .uhd4k: return String(localized: "4K")
        case .light: return String(localized: "軽量")
        }
    }

    var systemImage: String {
        switch self {
        case .sns: return "paperplane.fill"
        case .uhd4k: return "sparkles.tv"
        case .light: return "leaf.fill"
        }
    }

    var resolution: ResolutionCap {
        switch self {
        case .uhd4k: return .uhd4k
        case .sns, .light: return .fhd1080
        }
    }

    var quality: ExportQuality {
        switch self {
        case .sns, .uhd4k: return .high
        case .light: return .small
        }
    }

    var frameRate: Int { 30 }

    /// 画質だけを変える(比率・収め方・コーデックなどはそのまま。ビットレートは自動に戻す)。
    /// 解像度はプランの最高画質までに下げる(無料は SNS 向け・軽量も 720p)
    func apply(to canvas: CanvasSettings, cap: ResolutionCap) -> CanvasSettings {
        var c = canvas
        c.resolution = resolution.capped(at: cap)
        c.quality = quality
        c.bitrateMbps = nil
        return c
    }

    func matches(_ canvas: CanvasSettings, cap: ResolutionCap) -> Bool {
        canvas.resolution == resolution.capped(at: cap) && canvas.quality == quality
            && canvas.bitrateMbps == nil
    }
}

/// 表の行の色(編集画面の暗いパネルとそろえる)
fileprivate var exportFormBackground: Color { VM.Palette.background }
fileprivate var exportRowBackground: Color { VM.Palette.surface }

/// 秒 → "h:mm:ss" / "m:ss"
fileprivate func exportDurationString(_ seconds: Double) -> String {
    let total = Int(max(0, seconds.isFinite ? seconds : 0).rounded())
    let h = total / 3600
    let m = (total % 3600) / 60
    let s = total % 60
    if h > 0 {
        return String(format: "%d:%02d:%02d", h, m, s)
    }
    return String(format: "%d:%02d", m, s)
}

/// 秒の入力を読む。小数点が「,」の地域(ブラジル・スペインなど)や全角の数字・記号でも読めるように、
/// 半角にして「,」を「.」にそろえてから読む
fileprivate func exportParseSeconds(_ text: String) -> Double? {
    var s = text.trimmingCharacters(in: .whitespaces)
    s = s.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? s
    s = s.replacingOccurrences(of: ",", with: ".")
    return Double(s)
}

/// 秒を、端末の地域の書き方(小数点が「,」の地域など)で小数 1 桁にする。桁区切りは付けない(読み直せるように)
fileprivate func exportSecondsText(_ seconds: Double) -> String {
    seconds.formatted(.number.precision(.fractionLength(1)).grouping(.never))
}

/// 詳細設定で解像度を自分で選んだプロジェクト(プランが変わっても、解像度を選び直さない)。
/// UserDefaults にプロジェクトの ID で残す。画質のタイルを押したら外す
fileprivate enum ExportManualResolution {
    private static let key = "export.manualResolutionProjects"
    /// 残しておく数の上限(古いものから捨てる)
    private static let limit = 200

    static func isManual(_ id: UUID?) -> Bool {
        guard let id else { return false }
        return (UserDefaults.standard.stringArray(forKey: key) ?? []).contains(id.uuidString)
    }

    static func set(_ id: UUID?, manual: Bool) {
        guard let id else { return }
        var list = UserDefaults.standard.stringArray(forKey: key) ?? []
        let had = list.contains(id.uuidString)
        guard had != manual else { return }
        list.removeAll { $0 == id.uuidString }
        if manual {
            list.append(id.uuidString)
            if list.count > limit {
                list.removeFirst(list.count - limit)
            }
        }
        UserDefaults.standard.set(list, forKey: key)
    }
}

/// GIF 書き出しの範囲の決め方
fileprivate enum ExportGIFRange: String, CaseIterable, Identifiable {
    case whole, marker, custom

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .whole: return String(localized: "全体")
        case .marker: return String(localized: "マーカーの区間")
        case .custom: return String(localized: "開始〜終了")
        }
    }
}

// MARK: - 書き出し画面

struct ExportView: View {
    @Bindable var project: EditorProject
    /// 編集画面のプレーヤー(「比較を開く」で使う。省略時は比較画面用に内部で用意する)
    var player: PlayerController? = nil
    /// 開いているプロジェクト(ProjectLibrary の ID)。書き出し履歴のプロジェクト分けと、
    /// 前の結果がこのプロジェクトのものかの確認、手で選んだ解像度の記録に使う
    var projectID: UUID? = nil
    /// 編集画面の「元に戻す」(案件チェックで PR の文字を入れたとき・「5分に収める」で使う)
    var history: EditorHistory? = nil
    /// この画面を閉じて、おまかせ編集で場面を選び直す(分)
    var onRechoose: ((Int) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss

    @State private var estimate: StorageEstimate?
    /// 書き出し中に作っている映像(コンポジタが流すコマ)
    @State private var peek = AnalysisPeek.shared
    @AppStorage("exportSaveToPhotos") private var saveToPhotos: Bool = true
    @State private var isSavingToPhotos: Bool = false
    /// 「TikTok に投稿」で写真への保存・TikTok を開いている途中
    @State private var isPostingToTikTok: Bool = false
    @State private var alertTitle: String = ""
    @State private var alertMessage: String?
    @State private var alertOffersSettings: Bool = false
    /// 「詳細設定」を開いているか
    @State private var showAdvanced: Bool = false

    // 比較
    @State private var compareTarget: ExportRecord?
    @State private var comparePlayer: PlayerController?
    /// 履歴から消そうとしている書き出し(ファイルも消えるので、確認してから消す)
    @State private var historyToDelete: [ExportRecord] = []
    /// 「書き出した動画を整理」(ExportFilesView)を開いているか
    @State private var showExportFiles: Bool = false
    /// Exports フォルダの書き出し済みの動画の合計(空き容量が足りないときに「整理」を勧めるのに使う)
    @State private var exportedBytes: Int64 = 0
    /// 書き出し中のカードの「キャンセル」の確認
    @State private var confirmCancelExport = false
    @State private var reviewDelivery = false
    @State private var deliveryText = ""
    @State private var deliveryPack = false
    @State private var deliverySource: ProjectSnapshot?
    @State private var deliveryAccepted = false

    private func pauseForDelivery(pack: Bool) -> Bool {
        guard let brief = project.sponsorBrief else { return false }
        let live = project.snapshot()
        if deliveryAccepted, deliverySource == live {
            deliverySource = nil
            return false
        }
        let issues = SponsorCheck.run(brief, snapshot: live).filter { $0.status != .pass }
        guard !issues.isEmpty else { return false }
        // 長くなりすぎないように 3 件まで。どこで直すかも書く
        var text = issues.prefix(3).map { $0.title + "\n" + $0.detail }.joined(separator: "\n\n")
        let rest: Int = issues.count - 3
        if rest > 0 {
            text += "\n\n" + String(localized: "ほか \(rest) 件")
        }
        text += "\n\n" + String(localized: "直すときは「戻る」を押して、上の「案件チェック」を開いてください。")
        deliveryText = text
        deliveryPack = pack
        deliverySource = live
        reviewDelivery = true
        return true
    }
    /// 素材の動画が 50 / 60fps のとき、その値(それ以外は nil)。フレームレートが初期値の 30 のままなら、合わせるか勧める
    @State private var suggestedFrameRate: Int?

    // GIF
    @State private var showGIFPanel: Bool = false
    @State private var gifRangeMode: ExportGIFRange = .whole
    @State private var gifMarkerID: UUID?
    @State private var gifStartText: String = "0"
    @State private var gifEndText: String = ""
    /// GIF の開始・終了の欄を打っているか(数字キーボードに「完了」を出して閉じられるようにする)
    @FocusState private var gifFieldFocused: Bool
    @State private var gifFPS: Int = 12
    @State private var gifMaxWidth: Int = 480
    @State private var gifProgress: Double = 0
    @State private var gifTask: Task<Void, Never>?
    @State private var gifURL: URL?
    // SNS パック(まとめて書き出し)
    @State private var packLandscape = true
    @State private var packPortrait = true
    @State private var packCover = true
    @State private var packSRT = true
    @State private var packChapters = true
    @State private var packFiles: [URL] = []
    @State private var packOrigin: ExportSource?
    @State private var gifOrigin: ExportSource?
    @State private var preparingPack = false

    private var packSource: ExportSource {
        ExportSource(projectID: projectID, snapshot: project.snapshot(),
            variant: .pack(landscape: packLandscape, portrait: packPortrait,
                cover: packCover, srt: packSRT && !project.subtitles.isEmpty,
                chapters: packChapters && hasChapters))
    }

    private var gifSource: ExportSource? {
        guard let range = gifRange else { return nil }
        return ExportSource(projectID: projectID, snapshot: project.snapshot(),
            variant: .gif(start: range.start, end: range.end, fps: gifFPS, width: gifMaxWidth))
    }
    @State private var packMessage: String?
    /// サムネ・キャプションファイルなどを作れなかったときの理由(作れたものはそのまま残す)
    @State private var packError: String?
    /// SNS パックの動画の書き出しが終わるのを待っている(終わったら動画を「ファイルを送る」に足す)
    @State private var packAwaitingVideos = false
    /// プランで書き出せない理由(4K・長さ)。出ているあいだは確認を出す
    @State private var planBlock: PlanExportBlock?
    /// planBlock で止まった書き出し(「1080p で書き出す」「5分に収めて書き出す」で、その続きをする)
    @State private var blockedExport = BlockedExport.video

    private enum BlockedExport {
        case video, pack, review, audio
    }

    /// 「5分に収める」の進み具合と、静かな所だけでは足りなかったとき(PlanLengthNotice.swift)
    @State private var fitProgress: AudioToolProgress?
    @State private var fitTask: Task<Void, Never>?
    @State private var planShortage: PlanLengthShortage?
    /// プランの画面(PlanPaywallView)
    @State private var showPlans = false
    @State private var plans = PlanStore.shared
    @State private var gifError: String?

    private var exporter: ExportManager { ExportManager.shared }

    /// 選べるフレームレート(23.976 / 29.97 はそれぞれ 24 / 30 に丸める)
    private let frameRates: [Int] = [24, 25, 30, 50, 60]
    /// 選べる音声ビットレート(kbps)
    private let audioBitrates: [Int] = [128, 192, 256, 320]

    var body: some View {
        ZStack {
            mainContent
            if exporter.isRunning {
                // 書き出し中は、AI 処理と同じカード(作っている映像 + ロボット + 進み具合)を上に重ねる
                exportingOverlay
            }
            if let fitProgress {
                AudioToolProgressOverlay(progress: fitProgress) { fitTask?.cancel() }
            }
        }
        .onDisappear { fitTask?.cancel() }
        .planLengthShortage($planShortage, onRechoose: onRechoose, onPlans: { showPlans = true })
        .alert(planBlockTitle, isPresented: Binding(get: { planBlock != nil }, set: { if !$0 { planBlock = nil } }),
               presenting: planBlock) { block in
            if case .resolution = block {
                Button("\(plans.terms.maxResolution.displayName) で書き出す") {
                    planBlock = nil
                    project.canvas.resolution = plans.terms.maxResolution
                    continueExport()
                }
                // 書き出せる画質で続けるのを太字(既定)にする。プランを見るはふつうのボタン
                .keyboardShortcut(.defaultAction)
            }
            if case .length(let minutes) = block {
                Button("\(minutes)分に収めて書き出す") {
                    planBlock = nil
                    fitAndExport(minutes)
                }
                .keyboardShortcut(.defaultAction)
            }
            Button("プランを見る") {
                planBlock = nil
                showPlans = true
            }
            Button("キャンセル", role: .cancel) {}
        } message: { block in
            Text(planBlockMessage(block))
        }
        .sheet(isPresented: $showPlans) {
            PlanPaywallView()
        }
        // 書き出し中のカードの「キャンセル」は、編集画面のバナーの ■ と同じく確認してから止める
            .alert("案件の約束に要確認の項目があります", isPresented: $reviewDelivery) {
            Button("このまま書き出す") {
                deliveryAccepted = true
                if deliveryPack { makePack() } else { startExport() }
                deliveryAccepted = false
                if !reviewDelivery { deliverySource = nil }
            }
            Button("戻る", role: .cancel) { deliverySource = nil }
        } message: {
            Text(deliveryText)
        }
            .confirmationDialog("書き出しを止めますか?", isPresented: $confirmCancelExport, titleVisibility: .visible) {
            Button("止める", role: .destructive) {
                exporter.cancel()
            }
            Button("続ける", role: .cancel) {}
        }
        .onChange(of: exporter.isRunning) { _, running in
            if !running, packAwaitingVideos {
                finishPackVideos()
            }
        }
        .onChange(of: exporter.isSavingToPhotos) { _, saving in
            // 写真への保存が始まったら、もう止められないので「止めますか?」を閉じる
            if saving { confirmCancelExport = false }
        }
    }

    private var planBlockTitle: String {
        switch planBlock {
        case .resolution(let r):
            return String(localized: "\(r.displayName) は \(PlanTerms.lowestTier(allowing: r).displayName) で書き出せます")
        case .length: return String(localized: "書き出せる長さを超えています")
        case nil: return ""
        }
    }

    private func planBlockMessage(_ block: PlanExportBlock) -> String {
        switch block {
        case .resolution:
            return String(localized: "いまのプラン(\(plans.tier.displayName))では \(plans.terms.maxResolution.displayName) まで書き出せます。")
        case .length(let minutes):
            return PlanLengthFit.limitText(minutes)
        }
    }

    /// プランで止まった書き出しの続き
    private func continueExport() {
        switch blockedExport {
        case .video: startExport()
        case .pack: makePack()
        case .review: startReviewCopy()
        case .audio: startAudioOnlyExport()
        }
    }

    /// 静かな所だけを詰めて、いまのプランで書き出せる長さにしてから、そのまま書き出す
    private func fitAndExport(_ minutes: Int) {
        guard fitTask == nil else { return }
        fitTask = Task { @MainActor in
            let started = Date()
            let outcome = await PlanLengthFit.run(project, history: history, minutes: minutes) { fitProgress = $0 }
            // いま押した確認が閉じきってから、次の確認を出す(重なると、次の方が出ない)
            let rest = 0.5 - Date().timeIntervalSince(started)
            if rest > 0 { try? await Task.sleep(for: .seconds(rest)) }
            fitProgress = nil
            fitTask = nil
            switch outcome {
            case .done: continueExport()
            case .short(let found): planShortage = found
            case .cancelled: break
            case .failed:
                alertTitle = String(localized: "書き出せる長さを超えています")
                alertMessage = PlanLengthFit.failedText
            }
        }
    }

    /// プランで書き出せないときは理由を出して true
    private func blockedByPlan() -> Bool {
        if let block = plans.exportBlock(resolution: project.canvas.resolution, duration: timelineDuration) {
            planBlock = block
            return true
        }
        return false
    }

    private var exportingOverlay: some View {
        let progress = min(max(exporter.progress, 0), 1)
        let remaining = ExportTimeEstimator.shared.remainingText(isRunning: exporter.isRunning, progress: progress)
        // 残り時間と状態は行を分ける(幅まかせの改行で途中から次の行に落ちないように)
        // 100% のあと写真に保存している間は、止まって見えないようにカードの題でそう伝える(残り時間・状態の行は出さない)
        let savingToPhotos = exporter.isSavingToPhotos
        let detail = savingToPhotos
            ? String(localized: "写真への保存は途中で止められません。終わるまでお待ちください。")
            : [remaining, exporter.statusText].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
        // 写真に保存している間はもう止められないので、「キャンセル」を出さない
        let cancelAction: (() -> Void)? = savingToPhotos ? nil : { confirmCancelExport = true }
        return ZStack {
            Color.black.opacity(0.55)
                .ignoresSafeArea()
            WorkingCardWithAd { inlineAd in
                // 案内は、ロック中も続ける処理(iOS 26 の継続処理)が本当に動いているかで決める(BackgroundWorkNote)。
                // 編集に戻りたいときは「閉じて編集に戻る」(書き出しは続き、編集画面の上に進み具合が出る)。
                // 「キャンセル」は確認してから止める(閉じるつもりで押して長い書き出しを失わないように)
                AIWorkingCard(title: savingToPhotos ? String(localized: "写真に保存しています") : String(localized: "書き出しています"),
                              fraction: progress,
                              detail: detail.isEmpty ? nil : detail,
                              note: BackgroundWorkNote.export,
                              noteIcon: BackgroundWorkNote.exportIcon,
                              inlineAd: inlineAd,
                              showsScanning: false,
                              secondaryAction: WorkingCardAction(title: String(localized: "閉じて編集に戻る"),
                                                                 systemImage: "chevron.down",
                                                                 footnote: String(localized: "書き出しは続きます。進み具合は編集画面の上に出ます。"),
                                                                 action: { dismiss() }),
                              onCancel: cancelAction)
            }
        }
    }

    /// 書き出す前に見る行(案件の確認、型の書き出し設定、SNS の安全エリア)。
    /// Form の中に直接並べると、型の推論に時間がかかりすぎてビルドが通らないので分けてある
    @ViewBuilder
    private var checkRows: some View {
        if project.sponsorBrief != nil {
            sponsorSection
            RevisionRecheckSection(project: project)
                .listRowBackground(exportRowBackground)
            ReviewCopySection(number: reviewCopyNumber, disabled: !canStart) { startReviewCopy() }
                .listRowBackground(exportRowBackground)
        }
        VideoPatternExportRow(project: project, cap: plans.terms.maxResolution) {
            ExportManualResolution.set(projectID, manual: true)
        }
            .listRowBackground(exportRowBackground)
        SafeAreaCheckRow(project: project, history: history, onJump: jumpToTime)
            .listRowBackground(exportRowBackground)
    }

    private var mainContent: some View {
        NavigationStack {
            Form {
                resultSection
                summarySection
                // 案件の約束を書いてあるときは、書き出す前に見えるように上に出す
                checkRows
                presetSection
                frameRateHintSection
                advancedToggleSection
                if showAdvanced {
                    savedPresetSection
                    customSection
                    advancedSection
                    infoSection
                }
                if project.sponsorBrief == nil { sponsorSection }
                moreSection
                historySection
            }
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .background(exportFormBackground)
            .safeAreaInset(edge: .bottom) {
                // 書き出し画面にはバナー広告を出さない(いちばん押される「書き出す」ボタンのすぐ下になり、
                // 押し間違えのクリックで AdMob の制限を受けるおそれがあるため)
                bottomBar
                    // ボタンの下(ホームバーの所)に、後ろの表がすけて見えないように塗る
                    .background(VM.Palette.base.ignoresSafeArea(edges: .bottom))
            }
            .navigationTitle("書き出し")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("閉じる") { dismiss() }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完了") { gifFieldFocused = false }
                }
            }
            .sheet(isPresented: $showExportFiles, onDismiss: { recomputeEstimate() }) {
                // 書き出し済みの動画の整理(消すと履歴からも消える)
                NavigationStack {
                    ExportFilesView()
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("閉じる") { showExportFiles = false }
                            }
                        }
                }
                .vmScheme()
            }
            .sheet(item: $compareTarget) { record in
                CompareView(project: project,
                            player: player ?? comparePlayer ?? PlayerController(),
                            initialRecordID: record.id,
                            onReturnToEditor: {
                                // 「この位置で編集画面に戻る」は比較と書き出しの両方を閉じる
                                compareTarget = nil
                                dismiss()
                            },
                            projectID: projectID)
            }
            .onAppear {
                clearStaleResultIfNeeded()
                applyRecommendedPresetIfNeeded()
                reapplyPresetForCurrentPlan()
                recomputeEstimate()
            }
            .onChange(of: plans.terms.maxResolution) {
                // プランが変わったら(この画面からプランを買ったときなど)、下げていた画質を新しいプランの上限で選び直す
                reapplyPresetForCurrentPlan()
                recomputeEstimate()
            }
            .onDisappear {
                gifTask?.cancel()
            }
            .onChange(of: project.snapshot()) {
                recomputeEstimate()
            }
            .onChange(of: saveToPhotos) {
                // 「写真に保存」の分も空き容量に数えるので、切り替えたら見積もり直す
                recomputeEstimate()
            }
            .task(id: project.clips.map { $0.id }) {
                await detectSourceFrameRate()
            }
            .onChange(of: exporter.state) { oldValue, newValue in
                recomputeEstimate()
                // 書き出しが終わったら全画面広告(前の広告から間があいているときだけ)。
                // この画面が見えているときだけ出す(閉じて編集に戻ったあとは出さない。比較画面を開いている間も出さない)
                if newValue == .finished, oldValue != .finished, compareTarget == nil {
                    AdsManager.shared.showInterstitial(.exportFinished)
                }
            }
            .alert(alertTitle, isPresented: Binding(
                get: { alertMessage != nil },
                set: { if !$0 { alertMessage = nil } }
            )) {
                if alertOffersSettings {
                    Button("設定を開く") {
                        openSystemSettings()
                    }
                }
                Button("OK", role: .cancel) { }
            } message: {
                Text(alertMessage ?? "")
            }
            .confirmationDialog("書き出した動画を削除しますか?",
                                isPresented: Binding(
                                    get: { !historyToDelete.isEmpty },
                                    set: { if !$0 { historyToDelete = [] } }
                                ),
                                titleVisibility: .visible) {
                Button("削除", role: .destructive) {
                    for record in historyToDelete {
                        exporter.deleteRecord(record)
                    }
                    historyToDelete = []
                }
                Button("キャンセル", role: .cancel) {
                    historyToDelete = []
                }
            } message: {
                Text("書き出したファイルも消えます。写真アプリに保存したものは残ります。")
            }
        }
    }

    // MARK: 画質

    /// 開いたとき、画質(解像度・画質・fps・ビットレート)が作ったときの初期値のままなら、
    /// SNS 向けの画質にそろえる(比率には触らない)。詳細設定で解像度や画質を選んだプロジェクトは変えない
    private func applyRecommendedPresetIfNeeded() {
        guard !exporter.isRunning else { return }
        let canvas = project.canvas
        let defaults = CanvasSettings()
        guard canvas.resolution == defaults.resolution, canvas.quality == defaults.quality,
              canvas.frameRate == defaults.frameRate, canvas.bitrateMbps == nil else { return }
        let cap = plans.terms.maxResolution
        guard !ExportViewPreset.allCases.contains(where: { $0.matches(canvas, cap: cap) }) else { return }
        project.canvas = ExportViewPreset.sns.apply(to: canvas, cap: cap)
    }

    /// プランの上限で下げた画質(SNS 向け・軽量)のままなら、いまのプランの上限で選び直す
    /// (無料のときに開いて 720p に下げたあとで有料プランにしたとき。下げたままだと有料でも 720p で書き出されていた)。
    /// 上げるときだけ(プランが下がったときは書き出すときの確認に任せる)。詳細設定で解像度を選んだプロジェクトは変えない
    private func reapplyPresetForCurrentPlan() {
        guard !exporter.isRunning, !ExportManualResolution.isManual(projectID) else { return }
        let canvas = project.canvas
        let cap = plans.terms.maxResolution
        guard !ExportViewPreset.allCases.contains(where: { $0.matches(canvas, cap: cap) }) else { return }
        for preset in [ExportViewPreset.sns, ExportViewPreset.light] {
            let lowered = ResolutionCap.allCases.contains { lower in
                lower.maxShortSide < cap.maxShortSide && preset.matches(canvas, cap: lower)
            }
            if lowered {
                project.canvas = preset.apply(to: canvas, cap: cap)
                return
            }
        }
    }

    /// 同じ作品の完了結果は残し、現在の設定と一致する間だけ共有する。
    private func clearStaleResultIfNeeded() {
        if packOrigin == nil, let source = exporter.resultSource, source.projectID == projectID,
        case let .pack(h, v, cover, srt, chapters) = source.variant {
            packLandscape = h
            packPortrait = v
            packCover = cover
            packSRT = srt
            packChapters = chapters
            packOrigin = source
        }
        guard !exporter.isRunning else { return }
        switch exporter.state {
        case .finished, .failed, .cancelled:
            break
        default:
            return
        }
        if let source = exporter.resultSource, source.projectID == projectID,
        (exporter.state == .finished && exporter.lastOutputURL != nil) || source.snapshot == project.snapshot() {
            return
        }
        exporter.clearResult()
    }

    private var presetSection: some View {
        Section {
            HStack(spacing: 10) {
                ForEach(ExportViewPreset.allCases) { preset in
                    presetTile(preset)
                }
            }
            .padding(.vertical, 4)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
        } footer: {
            if !ExportViewPreset.allCases.contains(where: { $0.matches(project.canvas, cap: plans.terms.maxResolution) }) {
                Text("詳細設定の値で書き出します")
            }
        }
    }

    private func presetTile(_ preset: ExportViewPreset) -> some View {
        let cap = plans.terms.maxResolution
        // 4K を押せないプラン(無料・Standard)では王冠を付け、押したらプランの画面を出す(選ばない)。
        // SNS 向け・軽量はプランの最高画質に下げて選ぶ(下げた 4K は SNS 向けと同じ値になるので、選択中に見せない)
        let locked = preset == .uhd4k && !plans.terms.allows(preset.resolution)
        let selected = !locked && preset.matches(project.canvas, cap: cap)
        // 一覧の行の丸い角で切られるので、角ばった見た目でもここは丸くする
        let corner = max(BrandStyle.Radius.card, 18)
        return Button {
            EditorHaptics.tap()
            if locked {
                showPlans = true
                return
            }
            project.canvas = preset.apply(to: project.canvas, cap: cap)
            ExportManualResolution.set(projectID, manual: false)
        } label: {
            VStack(spacing: 8) {
                Image(systemName: preset.systemImage)
                    .font(.title2)
                    .foregroundStyle(selected ? VM.Palette.ink : Color.secondary)
                    .overlay(alignment: .topTrailing) {
                        if locked {
                            Image(systemName: "crown.fill")
                                .font(.caption2)
                                .foregroundStyle(VM.Palette.accentInk)
                                .offset(x: 12, y: -6)
                                .accessibilityLabel(Text("有料プラン"))
                        }
                    }
                Text(preset.title)
                    .font(VM.Font.label(.subheadline))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(selected ? VM.Palette.ink : Color.primary)
                // 実際に書き出す解像度(プランの上限で下がっていることが分かるように)
                Text(locked ? preset.resolution.displayName : preset.resolution.capped(at: cap).displayName)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            // 絵と文字がカードのふちに当たらないように空ける
            .padding(.vertical, 10)
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: 76)
            .background(selected ? BrandStyle.surfaceStrong : BrandStyle.surface,
                        in: RoundedRectangle(cornerRadius: corner))
            .brandSelected(selected, cornerRadius: corner)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(exporter.isRunning)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    // MARK: フレームレートの案内

    /// 素材が 50 / 60fps なのに、フレームレートが初期値の 30 のままのときに出す 1 行。押すと素材に合わせる。
    /// 勝手には変えない(いまあるプロジェクトの書き出しが変わらないように)。詳細設定で 30 以外を選んだあとは出さない
    @ViewBuilder
    private var frameRateHintSection: some View {
        let baseRate: Int = CanvasSettings().frameRate
        if let fps = suggestedFrameRate, !project.isEmpty,
           project.canvas.frameRate == baseRate || project.canvas.frameRate == fps {
            // 合わせたあとも行は消さない(チェック付きで残し、もう一度押すと元に戻す)
            let matched: Bool = project.canvas.frameRate == fps && fps != baseRate
            Section {
                Button {
                    EditorHaptics.tap()
                    project.canvas.frameRate = matched ? baseRate : fps
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: matched ? "checkmark.circle.fill" : "speedometer")
                            .foregroundStyle(matched ? VM.Palette.success : VM.Palette.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            if matched {
                                Text("\(fps)fps で書き出します")
                                    .font(VM.Font.label(.subheadline))
                                    .foregroundStyle(Color.primary)
                                Text("素材と同じです。もう一度押すと \(baseRate)fps に戻します。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("\(fps)fps に変更")
                                    .font(VM.Font.label(.subheadline))
                                    .foregroundStyle(Color.primary)
                                Text("素材は \(fps)fps です。いまの設定は \(project.canvas.frameRate)fps です。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(exporter.isRunning)
            }
            .listRowBackground(exportRowBackground)
        }
    }

    /// 素材の動画のフレームレートを調べる。動画クリップ(先頭から 12 個まで。同じ素材は 1 回)の半分より多くが
    /// 50fps 以上なら、60(55 以上が多いとき)か 50 を勧める。読めない素材は 30 として数える
    private func detectSourceFrameRate() async {
        var seen = Set<URL>()
        var urls: [URL] = []
        for clip in project.clips where !clip.isStill {
            if seen.insert(clip.url).inserted {
                urls.append(clip.url)
            }
            if urls.count >= 12 { break }
        }
        guard !urls.isEmpty else {
            suggestedFrameRate = nil
            return
        }
        var near60 = 0
        var near50 = 0
        for url in urls {
            let rate = await FlowSlowRenderer.sourceFrameRate(of: url)
            if Task.isCancelled { return }
            if rate >= 55 {
                near60 += 1
            } else if rate >= 49 {
                near50 += 1
            }
        }
        if (near60 + near50) * 2 > urls.count {
            suggestedFrameRate = near60 >= near50 ? 60 : 50
        } else {
            suggestedFrameRate = nil
        }
    }

    // MARK: 作品の見本・長さ・大きさ

    private var outputSize: CGSize {
        CompositionBuilder.renderSize(for: project.snapshot(), purpose: .export)
    }

    /// 出力の幅 / 高さ
    private var outputAspect: CGFloat {
        let size = outputSize
        guard size.width > 0, size.height > 0 else { return 9.0 / 16.0 }
        return size.width / size.height
    }

    private var summaryLine: String {
        var text = exportDurationString(timelineDuration)
        if let estimate {
            text += String(localized: "・約 ") + StorageEstimator.formatBytes(estimate.estimatedOutputBytes)
        }
        return text
    }

    private var summarySection: some View {
        Section {
            // 書き終わったあとは、上の完成した動画を見せるので出さない(整理で消したあとは出す)
            if !isFinishedWithOutput {
                VStack(spacing: 10) {
                    ExportPosterView(project: project, aspect: outputAspect)
                    Text(summaryLine)
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }
            Toggle("写真に保存", isOn: $saveToPhotos)
                .disabled(exporter.isRunning)
        }
        .listRowBackground(exportRowBackground)
    }

    /// 空き容量が足りないときに出す「書き出した動画を整理(合計)」。アプリの中の書き出し済みの動画を消すいちばん早い方法
    /// (写真アプリに保存したものは残る)
    private var cleanUpExportsButton: some View {
        Button {
            showExportFiles = true
        } label: {
            Label(String(localized: "書き出した動画を整理(\(StorageEstimator.formatBytes(exportedBytes)))"),
                  systemImage: "folder.badge.minus")
        }
        .font(.subheadline)
        .buttonStyle(.borderless)
        .frame(minHeight: 44)
    }

    private func shortfallText(_ estimate: StorageEstimate) -> String {
        // 「写真に保存」の分(写真アプリにできるもう 1 本)だけが足りないときは、オフにすれば書き出せることを伝える
        if saveToPhotos, estimate.availableBytes >= estimate.requiredBytes - estimate.estimatedOutputBytes {
            return String(localized: "空き容量が足りません(写真に保存する分を含む)。あと ") + StorageEstimator.formatBytes(estimate.shortfallBytes)
                + String(localized: " 空けるか、「写真に保存」をオフにしてください")
        }
        return String(localized: "空き容量が足りません。あと ") + StorageEstimator.formatBytes(estimate.shortfallBytes)
            + String(localized: " 空けるか「軽量」を選んでください")
    }

    // MARK: 詳細設定

    private var advancedToggleSection: some View {
        Section {
            Button {
                withAnimation {
                    showAdvanced.toggle()
                }
            } label: {
                HStack {
                    Label("詳細設定", systemImage: "slider.horizontal.3")
                        .foregroundStyle(Color.primary)
                    Spacer()
                    Image(systemName: showAdvanced ? "chevron.up" : "chevron.down")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .listRowBackground(exportRowBackground)
    }

    private var savedPresetSection: some View {
        Section {
            ExportPresetBar(project: project, isDisabled: exporter.isRunning)
        } header: {
            Text("保存した設定")
        }
        .listRowBackground(exportRowBackground)
    }

    /// 比率と収め方は編集画面で決めるので、ここでは解像度と画質だけ
    private var customSection: some View {
        Section {
            Picker("解像度", selection: resolutionBinding) {
                ForEach(ResolutionCap.allCases) { r in
                    if plans.terms.allows(r) {
                        Text(r.displayName).tag(r)
                    } else {
                        Text("\(r.displayName)(有料プラン)").tag(r)
                    }
                }
            }
            Picker("画質", selection: $project.canvas.quality) {
                ForEach(ExportQuality.allCases) { q in
                    Text(q.displayName).tag(q)
                }
            }
        } header: {
            Text("画質")
        }
        .listRowBackground(exportRowBackground)
        .disabled(exporter.isRunning)
    }

    /// 詳細設定の解像度。自分で選んだら覚えておき、プランが変わっても選び直さない(reapplyPresetForCurrentPlan)
    private var resolutionBinding: Binding<ResolutionCap> {
        Binding<ResolutionCap>(
            get: { project.canvas.resolution },
            set: { newValue in
                project.canvas.resolution = newValue
                ExportManualResolution.set(projectID, manual: true)
            }
        )
    }

    /// 画質・解像度・コーデックから自動で決まる映像ビットレート(Mbps)。
    /// 書き出しエンジン(StorageEstimator.videoBitrate)と同じ計算を、手動指定なしの状態で行う
    private var autoBitrateMbps: Int {
        var snapshot = project.snapshot()
        snapshot.canvas.bitrateMbps = nil
        let bps = Double(StorageEstimator.videoBitrate(for: snapshot))
        let mbps = (bps / 1_000_000).rounded()
        return Int(min(max(mbps, 2), 100))
    }

    /// 手動ビットレートのオン / オフ(nil = 自動)
    private var manualBitrateBinding: Binding<Bool> {
        Binding<Bool>(
            get: { project.canvas.bitrateMbps != nil },
            set: { manual in
                if manual {
                    if project.canvas.bitrateMbps == nil {
                        project.canvas.bitrateMbps = Double(autoBitrateMbps)
                    }
                } else {
                    project.canvas.bitrateMbps = nil
                }
            }
        )
    }

    private var bitrateSliderBinding: Binding<Double> {
        Binding<Double>(
            get: { min(max(project.canvas.bitrateMbps ?? Double(autoBitrateMbps), 2), 100) },
            set: { newValue in
                project.canvas.bitrateMbps = min(max(newValue.rounded(), 2), 100)
            }
        )
    }

    /// HDR を維持できるコーデックか(H.264 は 8bit のみ)。「HDR を残す」は今は隠している(下の advancedSection を参照)
    private var hdrAvailable: Bool {
        project.canvas.codec != .h264
    }

    private var advancedSection: some View {
        Section {
            Picker("コーデック", selection: $project.canvas.codec) {
                ForEach(ExportCodec.allCases) { codec in
                    Text(codec.displayName).tag(codec)
                }
            }

            Toggle("ビットレートを指定", isOn: manualBitrateBinding)

            if let mbps = project.canvas.bitrateMbps {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("ビットレート")
                        Spacer()
                        Text("\(Int(mbps.rounded())) Mbps")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: bitrateSliderBinding, in: 2...100, step: 1)
                    HStack {
                        Text("小さい")
                        Spacer()
                        Text("きれい")
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
            } else {
                LabeledContent("ビットレート", value: String(localized: "自動・約 \(autoBitrateMbps) Mbps"))
            }

            Picker("音質", selection: $project.canvas.audioBitrateKbps) {
                ForEach(audioBitrates, id: \.self) { kbps in
                    Text(audioQualityLabel(kbps)).tag(kbps)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("形式")
                Picker("形式", selection: $project.canvas.fileFormat) {
                    ForEach(ExportFileFormat.allCases) { format in
                        Text(format.displayName).tag(format)
                    }
                }
                .pickerStyle(.segmented)
                Text("迷ったら MP4")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("フレームレート")
                Picker("フレームレート", selection: $project.canvas.frameRate) {
                    ForEach(frameRates, id: \.self) { fps in
                        Text("\(fps)").tag(fps)
                    }
                }
                .pickerStyle(.segmented)
                Text("ふつうは 30。動きが速いなら 60")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            // 「HDR(明るさの幅が広い映像)を残す」のトグルとその説明は隠している。
            // 合成(VideoCompositor)が 8bit SDR のため、HDR の印だけ付いた SDR の映像になってしまう。
            // 本当の HDR 合成ができるまで、ExportManager でも preserveHDR を常にオフにして書き出す

            Toggle("字幕を映像に入れる", isOn: $project.canvas.burnInSubtitles)
        } header: {
            Text("ファイルの細かい設定")
        }
        .listRowBackground(exportRowBackground)
        .disabled(exporter.isRunning)
        .onChange(of: project.canvas.codec) { _, codec in
            if codec == .h264, project.canvas.preserveHDR {
                project.canvas.preserveHDR = false
            }
        }
    }

    private func audioQualityLabel(_ kbps: Int) -> String {
        let word: String
        switch kbps {
        case ..<160: word = String(localized: "ふつう")
        case ..<224: word = String(localized: "標準")
        case ..<288: word = String(localized: "高音質")
        default: word = String(localized: "最高音質")
        }
        return word + " \(kbps) kbps"
    }

    // MARK: 情報

    private var infoSection: some View {
        let snapshot = project.snapshot()
        let size = CompositionBuilder.renderSize(for: snapshot, purpose: .export)
        return Section {
            LabeledContent("出力サイズ", value: "\(Int(size.width.rounded())) × \(Int(size.height.rounded()))")
            LabeledContent("長さ", value: exportDurationString(timelineDuration))
            LabeledContent("クリップ数", value: "\(snapshot.clips.count)")
            if let estimate {
                LabeledContent("ファイルの大きさ", value: StorageEstimator.formatBytes(estimate.estimatedOutputBytes))
                LabeledContent("作業に必要な空き", value: StorageEstimator.formatBytes(estimate.requiredBytes))
                LabeledContent("いまの空き容量", value: StorageEstimator.formatBytes(estimate.availableBytes))
            }
        } header: {
            Text("くわしい情報")
        }
        .listRowBackground(exportRowBackground)
    }

    // MARK: その他の書き出し・履歴

    /// 編集画面のその時刻へ移る(書き出しの画面は閉じる)
    private var jumpToTime: ((Double) -> Void)? {
        guard let player else { return nil }
        return { time in
            player.seek(to: time)
            dismiss()
        }
    }

    private var sponsorSection: some View {
        Section {
            NavigationLink {
                SponsorCheckView(project: project, history: history, onJump: jumpToTime, isEmbedded: true,
                    deliveryProjectID: projectID)
            } label: {
                SponsorSummaryRow(project: project, showsChevron: false)
                    .frame(minHeight: 44, alignment: .leading)
            }
        }
        .listRowBackground(exportRowBackground)
    }

    private var moreSection: some View {
        Section {
            NavigationLink {
                extrasPage
            } label: {
                Label("その他の書き出し", systemImage: "ellipsis.circle")
                    .frame(minHeight: 44, alignment: .leading)
            }
        }
        .listRowBackground(exportRowBackground)
    }

    private var extrasPage: some View {
        Form {
            if exporter.isRunning {
                Section {
                    runningLine
                }
                .listRowBackground(exportRowBackground)
            }
            packSection
            extrasSection
        }
        .scrollContentBackground(.hidden)
        .background(exportFormBackground)
        .navigationTitle("その他の書き出し")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: 下の書き出しボタン(常に表示)

    private var bottomBar: some View {
        VStack(spacing: 6) {
            if exporter.isRunning {
                runningLine
            } else if isFinishedWithOutput, let url = exporter.lastOutputURL {
                // 書き出しが終わったら、下のボタンは「共有」1 つにする(同じ形のボタンが上下に 2 つ並ばないように)。
                // 縦横同時で 2 本できたときは 2 本とも送る
                let outputs = exporter.lastRunOutputURLs
                let reviewCopy = exporter.resultSource?.isReviewCopy == true
                if reviewCopy {
                    Text("企業確認用の動画です。納品には「書き出す」で作った動画を使ってください。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                if lastOutputIsVideo, !reviewCopy {
                    SaveVideoPatternButton(project: project)
                    VideoPatternUpdateButton(project: project, projectID: projectID)
                    if let id = projectID, let source = exporter.resultSource,
                    source.projectID == id, source.snapshot.sponsorBrief != nil {
                        JobDeliveryButton(id:id,source:source.snapshot,url:url)
                    }
                }
                if outputs.count > 1 {
                    ShareLink(items: outputs) {
                        Label("共有", systemImage: "square.and.arrow.up")
                            .font(VM.Font.heading)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(BrandProminentButtonStyle())
                } else {
                    ShareLink(item: url) {
                        Label("共有", systemImage: "square.and.arrow.up")
                            .font(VM.Font.heading)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(BrandProminentButtonStyle())
                }
                if lastOutputIsVideo, TikTokShare.isAvailable, !reviewCopy {
                    // TikTok に直接送る(写真に保存した動画を渡す。まだなら先に保存する)
                    Button {
                        postToTikTok()
                    } label: {
                        if isPostingToTikTok {
                            HStack(spacing: 8) {
                                ProgressView()
                                Text("TikTok を開いています…")
                            }
                            .frame(maxWidth: .infinity, minHeight: 44)
                        } else {
                            Label("TikTok に投稿", systemImage: "music.note")
                                .font(VM.Font.heading)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(isPostingToTikTok || isSavingToPhotos)
                }
                Button {
                    startExport()
                } label: {
                    reviewCopy ? Text("納品用の動画を書き出す") : Text("もう一度書き出す")
                }
                .font(.subheadline)
                .buttonStyle(.borderless)
                .frame(minHeight: 44)
                .disabled(!canStart)
                // 要らなくなった書き出し済みの動画を消す(ExportFilesView)
                Button {
                    showExportFiles = true
                } label: {
                    Label("書き出した動画を整理", systemImage: "folder.badge.minus")
                }
                .font(.subheadline)
                .buttonStyle(.borderless)
                .frame(minHeight: 44)
            } else {
                Button {
                    if outputStatus == .changed, let source = exporter.resultSource,
                    case .pack = source.variant, packLandscape || packPortrait {
                        makePack()
                    } else {
                        startExport()
                    }
                } label: {
                    Text(outputStatus == .changed ? String(localized: "変更を反映して書き出す") : String(localized: "書き出す"))
                        .font(VM.Font.heading)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(BrandProminentButtonStyle())
                .disabled(!canStart)

                if let reason = disabledReason {
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(VM.Palette.danger)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                // 空き容量が足りないときは、アプリの中の書き出し済みの動画の整理を勧める
                if let estimate, !estimate.canExport, !project.isEmpty, exportedBytes > 0 {
                    cleanUpExportsButton
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(VM.Palette.bar)
    }

    // MARK: 書き出し

    /// 出力タイムラインの長さ(トランジションの重なりを反映)
    private var timelineDuration: Double {
        let total = CompositionBuilder.playbackDuration(for: project.snapshot())
        return total.isFinite ? max(0, total) : 0
    }

    private var disabledReason: String? {
        if project.isEmpty { return String(localized: "動画を追加すると書き出せます") }
        if exporter.isRunning { return nil }
        if let estimate, !estimate.canExport { return shortfallText(estimate) }
        return nil
    }

    private var canStart: Bool {
        guard !project.isEmpty, !exporter.isRunning, !preparingPack else { return false }
        guard let estimate else { return false }
        return estimate.canExport
    }

    private var outputStatus: ExportSource.Status {
        guard let source = exporter.resultSource else { return .unavailable }
        let now: ExportSource
        if case .pack = source.variant {
            now = packSource
        } else if source.isReviewCopy {
            // 確認用の動画は、作品が同じなら「できたて」として共有を出す
            now = ExportSource(projectID: projectID, snapshot: project.snapshot(), variant: source.variant)
        } else {
            now = ExportSource(projectID: projectID, snapshot: project.snapshot())
        }
        return ExportSource.status(finished: !exporter.isRunning && exporter.state == .finished,
            hasFile: exporter.lastOutputURL != nil,
            source: source, now: now)
    }

    private var isFinishedWithOutput: Bool { outputStatus == .current }

    /// 直前の出力が動画か(音声のみ書き出しのときは「写真に保存」を出さない)
    private var lastOutputIsVideo: Bool {
        guard let url = exporter.lastOutputURL else { return false }
        return ["mp4", "mov", "m4v"].contains(url.pathExtension.lowercased())
    }

    /// 書き出し中の 1 行(カードの下に隠れる場所用)
    private var runningLine: some View {
        let progress = min(max(exporter.progress, 0), 1)
        return HStack(spacing: 10) {
            ProgressView(value: progress)
            if exporter.isSavingToPhotos {
                // 100% のあと写真に保存している間
                Text("写真に保存しています")
                    .font(.subheadline)
                    .lineLimit(1)
            } else {
                Text(verbatim: "\(Int((progress * 100).rounded()))%")
                    .font(.subheadline.monospacedDigit())
            }
        }
        .padding(.vertical, 4)
    }

    /// 書き出しの結果(完了・失敗・中止)。いちばん上に出す
    @ViewBuilder
    private var resultSection: some View {
        if !exporter.isRunning {
            switch exporter.state {
            case .finished where !isFinishedWithOutput:
                EmptyView()
            case .finished, .failed, .cancelled:
                Section {
                    resultView
                }
                .listRowBackground(exportRowBackground)
            default:
                EmptyView()
            }
        }
    }

    private var finishedText: String {
        if exporter.savedToPhotos { return String(localized: "写真アプリに保存しました") }
        return lastOutputIsVideo ? String(localized: "動画をアプリ内に書き出しました") : String(localized: "音声を書き出しました")
    }

    @ViewBuilder
    private var resultView: some View {
        switch exporter.state {
        case .finished:
            VStack(spacing: 14) {
                // 完成した動画を大きく見せる(音声だけのときはロボットのバンザイ)
                if let url = exporter.lastOutputURL, lastOutputIsVideo {
                    FinishedVideoPreview(url: url)
                    if isFinishedWithOutput, let source = exporter.resultSource {
                        VM2QualityButton(urls: exporter.lastRunOutputURLs.isEmpty ? [url] : exporter.lastRunOutputURLs, snapshot: source.snapshot)
                    }
                } else {
                    RobotWorkshop(clip: .exportComplete)
                }
                HStack(spacing: 6) {
                    if lastOutputIsVideo {
                        RobotWorkshop(clip: .exportCompleteSmall)
                            .frame(width: 52)
                    }
                    Label(finishedText, systemImage: "checkmark.circle.fill")
                        .font(VM.Font.heading)
                        .foregroundStyle(VM.Palette.success)
                }
                if exporter.stoppedAfterFirstJob {
                    Text("1 本目だけできました。2 本目は止まったので作られていません。もう一度書き出してください。")
                        .font(.caption)
                        .foregroundStyle(VM.Palette.warning)
                        .multilineTextAlignment(.center)
                }
                if exporter.lastRunOutputURLs.count > 1 {
                    Text("\(exporter.lastRunOutputURLs.count) 本の動画ができました。下の「共有」でまとめて送れます。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                if !exporter.savedToPhotos && lastOutputIsVideo {
                    photoSaveFallback
                }
                // 共有ボタンは画面の下(bottomBar)。感想と広告はここ。
                // 広告は最初から高さ 72 の枠を取る(あとから差し込まれて下の行がずれ、押し間違えにならないように)
                ExportFeedbackCard()
                    .frame(maxWidth: .infinity, alignment: .leading)
                NativeAdCard(reservesSpace: true)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        case .failed(let message):
            VStack(alignment: .leading, spacing: 6) {
                Label("書き出せませんでした", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(VM.Palette.danger)
                if exporter.failureKind == .unreadableMedia || exporter.failureKind == .leftApp {
                    // 読めない素材: 文に素材の名前と直し方が入っているので、それだけを出す
                    // (前は上に「もう一度「書き出す」を押してください」が出て、押し直しても同じ所で止まっていた)
                    Text(message)
                        .font(.subheadline)
                } else {
                    Text(failureAction(for: exporter.failureKind))
                        .font(.subheadline)
                    Text(String(localized: "詳細: ") + message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                // 空き容量が足りなかったときは、書き出し済みの動画の整理を勧める
                if exporter.failureKind == .disk, exportedBytes > 0 {
                    cleanUpExportsButton
                }
            }
            .padding(.vertical, 4)
        case .cancelled:
            // 自分で止めたのか、ロック中に止まったのかを伝える(ExportManager.finishCancelled が入れた文)
            Text(exporter.statusText)
                .foregroundStyle(.secondary)
        default:
            EmptyView()
        }
    }

    /// 「写真に保存」がオフだった・保存できなかったときの、保存し直すボタン
    private var photoSaveFallback: some View {
        VStack(spacing: 4) {
            if let photoError = exporter.photoSaveError {
                // 「写真に保存」がオンだったのに保存できなかった(許可していない・空き容量など)
                Label("写真に保存できませんでした", systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .foregroundStyle(VM.Palette.warning)
                Text(photoError)
                    .font(.caption)
                    .foregroundStyle(VM.Palette.warning)
                    .multilineTextAlignment(.center)
                if exporter.photoSaveNeedsPermission {
                    Button {
                        openSystemSettings()
                    } label: {
                        Label("設定を開く", systemImage: "gear")
                    }
                    .buttonStyle(.borderless)
                    .frame(minHeight: 44)
                }
            }
            Button {
                saveToPhotosLibrary()
            } label: {
                if isSavingToPhotos {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("保存中…")
                    }
                } else {
                    Label(exporter.photoSaveError == nil ? String(localized: "写真に保存") : String(localized: "もう一度写真に保存"),
                          systemImage: "photo.on.rectangle")
                }
            }
            .buttonStyle(.borderless)
            .frame(minHeight: 44)
            .disabled(isSavingToPhotos || exporter.lastOutputURL == nil)
        }
    }

    /// 失敗の種類から「次にすること」を先に伝える(写真の許可がないときは失敗にならず、完了の画面で「設定を開く」を出す)
    private func failureAction(for kind: ExportFailureKind) -> String {
        switch kind {
        case .disk:
            return String(localized: "不要な写真・動画・アプリを削除して空きを増やすか、画質を下げてから、もう一度「書き出す」を押してください。")
        case .noClips:
            return String(localized: "編集画面で動画を追加してから書き出してください。")
        // .unreadableMedia は、結果の画面が理由の文だけを出すのでここは使わない(resultView)
        case .hdr, .other, .unreadableMedia, .leftApp:
            return String(localized: "もう一度「書き出す」を押してください。続くときは、解像度や画質を下げるか、アプリを開き直してからお試しください。")
        }
    }

    // MARK: 処理

    private func recomputeEstimate() {
        // 「写真に保存」がオンなら、写真アプリにできるもう 1 本の分も必要な空きに数える(足りなければ始める前に知らせる)
        estimate = StorageEstimator.estimate(for: project.snapshot(), savingToPhotos: saveToPhotos)
        exportedBytes = ExportFileStore.totalSize(of: ExportFileStore.listFiles())
    }

    private func startExport() {
        recomputeEstimate()
        guard canStart else { return }
        blockedExport = .video
        guard !blockedByPlan() else { return }
        guard !pauseForDelivery(pack: false) else { return }
        let snapshot = project.snapshot()
        let wantsPhotos = saveToPhotos
        exporter.start(snapshot: snapshot, saveToPhotos: wantsPhotos,
                       source: ExportSource(projectID: projectID, snapshot: snapshot))
        // 書き出しは広告の間も続く。初回は通知・写真の許可の確認(ExportManager が開始時に聞く)が出ることがあるので、
        // 出るかもしれないときは全画面広告を出さない(システムの確認の上に重ねない)
        Task { @MainActor in
            let mayPrompt = await ExportManager.permissionPromptMayAppear(saveToPhotos: wantsPhotos)
            guard !mayPrompt, exporter.isRunning else { return }
            // iOS 26 でロック中も続ける処理を受け付けてもらえなかったときは出さない
            // (広告からアプリの外に出ると、約 30 秒で書き出しが止まるため)
            guard !BackgroundWorkNote.canContinueInBackground || BackgroundWorkNote.continues(.export) else { return }
            AdsManager.shared.showInterstitial(.exportStart)
        }
    }

    /// 次に保存する稿の番号(まだ何も保存していなければ第 1 稿)
    private var reviewCopyNumber: Int {
        guard let id = projectID, let rows = try? JobArchive.read(id) else { return 1 }
        return JobSummary.next(rows)
    }

    /// 企業確認用の動画(稿の番号と時刻入り)を書き出す。作品は変えない(ReviewCopy.swift)。
    /// 通常の書き出しと区別する(source.variant = .review)。納品の記録・型の保存・TikTok 投稿は出さない
    private func startReviewCopy() {
        recomputeEstimate()
        guard canStart else { return }
        let original = project.snapshot()
        let number = reviewCopyNumber
        guard let copy = ReviewCopy.snapshot(original, number: number) else { return }
        blockedExport = .review
        if let block = plans.exportBlock(resolution: copy.canvas.resolution, duration: timelineDuration) {
            planBlock = block
            return
        }
        exporter.start(snapshot: copy, saveToPhotos: saveToPhotos,
                       source: ExportSource(projectID: projectID, snapshot: original, variant: .review(number: number)))
        Analytics.shared.track("review_copy_export")
    }

    private func saveToPhotosLibrary() {
        guard !isSavingToPhotos else { return }
        isSavingToPhotos = true
        Task { @MainActor in
            do {
                try await exporter.saveLastOutputToPhotos()
                isSavingToPhotos = false
                showAlert(title: String(localized: "保存しました"), message: String(localized: "動画を写真アプリに保存しました。"))
            } catch {
                isSavingToPhotos = false
                if (error as? ExportManagerError) == .photosAccessDenied {
                    showAlert(title: String(localized: "写真に保存できませんでした"),
                              message: String(localized: "「設定を開く」→「写真」で写真の追加を許可してから、もう一度「写真に保存」を押してください。\n\n詳細: ") + error.localizedDescription,
                              offersSettings: true)
                } else {
                    // 許可の問題ではない(空き容量・写真ライブラリ側の失敗など)ので「設定を開く」は出さない
                    showAlert(title: String(localized: "写真に保存できませんでした"),
                              message: String(localized: "もう一度「写真に保存」を押してください。\n\n詳細: ") + error.localizedDescription)
                }
            }
        }
    }

    /// 書き出した動画を TikTok に送る。Share Kit は写真ライブラリの動画しか受け取らないので、まだなら先に写真に保存する
    private func postToTikTok() {
        guard !isPostingToTikTok, isFinishedWithOutput, lastOutputIsVideo,
        let url = exporter.lastOutputURL else { return }
        isPostingToTikTok = true
        Task { @MainActor in
            guard isFinishedWithOutput, exporter.lastOutputURL == url else {
                isPostingToTikTok = false
                return
            }
            var assetID = exporter.photoAssetIdentifier(for: url)
            if assetID == nil {
                do {
                    try await exporter.saveLastOutputToPhotos(onlyLast: true)
                } catch {
                    isPostingToTikTok = false
                    showAlert(title: String(localized: "TikTok に送れませんでした"),
                              message: String(localized: "TikTok に送るには、先に写真アプリへの保存が必要です。\n\n詳細: ") + error.localizedDescription,
                              offersSettings: (error as? ExportManagerError) == .photosAccessDenied)
                    return
                }
                assetID = exporter.photoAssetIdentifier(for: url)
            }
            guard let assetID else {
                isPostingToTikTok = false
                showAlert(title: String(localized: "TikTok に送れませんでした"),
                          message: String(localized: "写真アプリに保存した動画が見つかりませんでした。「写真に保存」を押してから、もう一度お試しください。"))
                return
            }
            guard !Task.isCancelled, isFinishedWithOutput, exporter.lastOutputURL == url else {
                isPostingToTikTok = false
                return
            }
            Analytics.shared.track("tiktok_share_start")
            TikTokShare.share(localIdentifiers: [assetID]) { outcome in
                isPostingToTikTok = false
                switch outcome {
                case .success:
                    Analytics.shared.track("tiktok_share_done")
                case .cancelled, .notInstalled:
                    // やめたとき・TikTok が無いとき(SDK が App Store の案内を出す)は何も言わない
                    break
                case .failed(let message):
                    showAlert(title: String(localized: "TikTok に送れませんでした"), message: message)
                }
            }
            // TikTok に切り替わったら、結果を待たずにボタンを戻す(戻り先が開けないときも押し直せるように)
            try? await Task.sleep(for: .seconds(2))
            isPostingToTikTok = false
        }
    }

    private func showAlert(title: String, message: String, offersSettings: Bool = false) {
        alertTitle = title
        alertOffersSettings = offersSettings
        alertMessage = message
    }

    private func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    // MARK: その他の書き出し(縦横同時・音声のみ・GIF・チャプター)

    private var hasChapters: Bool {
        project.markers.contains { $0.kind == .chapter }
    }

    /// GIF の範囲に使えるマーカー(ビートは除く)
    private var gifMarkers: [TimelineMarker] {
        project.markers.filter { $0.kind != .beat }.sorted { $0.time < $1.time }
    }

    private var gifRange: (start: Double, end: Double)? {
        let total = timelineDuration
        guard total > 0 else { return nil }
        switch gifRangeMode {
        case .whole:
            return (0, total)
        case .marker:
            let markers = gifMarkers
            guard let id = gifMarkerID ?? markers.first?.id,
                  let i = markers.firstIndex(where: { $0.id == id }) else { return nil }
            let start = min(max(0, markers[i].time), total)
            let end = (i + 1 < markers.count) ? min(max(0, markers[i + 1].time), total) : total
            return end - start > 0.1 ? (start, end) : nil
        case .custom:
            guard let s = exportParseSeconds(gifStartText),
                  let e = exportParseSeconds(gifEndText) else { return nil }
            let start = min(max(0, s), total)
            let end = min(max(0, e), total)
            return end - start > 0.1 ? (start, end) : nil
        }
    }

    private var gifRangeText: String {
        guard let range = gifRange else { return String(localized: "開始と終了を 0.1 秒以上あけて入力してください") }
        let length = range.end - range.start
        var text = String(localized: "\(exportDurationString(range.start)) 〜 \(exportDurationString(range.end))(\(String(format: "%.1f", length)) 秒)")
        if length > 15 {
            text += String(localized: " ・ 長いとファイルが大きくなります")
        }
        // コマ数の上限を超えるときは、範囲の最後まで入るようにコマの間隔を広げる(GIFExporter と同じ上限)
        let limit = gifFrameLimit
        if length > 0, length * Double(gifFPS) > Double(limit) {
            let effective = Double(limit) / length
            text += String(localized: " ・ 長いのでコマを間引きます(約 \(String(format: "%.1f", effective)) コマ/秒)")
        }
        return text
    }

    /// 選んだ横幅で作れる GIF の最大のコマ数(GIFExporter.frameLimit。縦長・大きい横幅ほど少ない)
    private var gifFrameLimit: Int {
        let width = CGFloat(gifMaxWidth)
        let aspect = max(outputAspect, 0.1)
        return GIFExporter.frameLimit(for: CGSize(width: width, height: (width / aspect).rounded()))
    }

    /// キャプションファイル・チャプター一覧は、中身があるときだけ数える
    private var packHasSelection: Bool {
        packLandscape || packPortrait || packCover
            || (packSRT && !project.subtitles.isEmpty) || (packChapters && hasChapters)
    }

    /// 1 回で、縦動画・横動画・サムネ・キャプションファイル・チャプター一覧をまとめて作る(縦横を同時に作るのもここ)
    private var packSection: some View {
        Section {
            Toggle("縦 9:16", isOn: $packPortrait)
            Toggle("横 16:9", isOn: $packLandscape)
            Toggle("サムネ", isOn: $packCover)
            if !project.subtitles.isEmpty {
                Toggle("字幕ファイル", isOn: $packSRT)
            }
            if hasChapters {
                Toggle("チャプター一覧", isOn: $packChapters)
            }
            Button {
                makePack()
            } label: {
                Label("SNS パックを作る", systemImage: "shippingbox")
            }
                .disabled(project.isEmpty || exporter.isRunning || preparingPack || packAwaitingVideos || !packHasSelection)
            if let packMessage {
                Text(packMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let packError {
                Text(packError)
                    .font(.caption)
                    .foregroundStyle(VM.Palette.warning)
            }
            if !packFiles.isEmpty, packOrigin == packSource {
                ShareLink(items: packFiles) {
                    Label("ファイルを送る", systemImage: "square.and.arrow.up")
                }
            }
        } header: {
            Text("SNS パック")
        }
        .listRowBackground(exportRowBackground)
    }

    private func makePack() {
        guard !preparingPack, !packAwaitingVideos, !exporter.isRunning else { return }
        // 動画を作るときだけプランで止める(サムネ・字幕・チャプターだけなら止めない)
        blockedExport = .pack
        if packLandscape || packPortrait, blockedByPlan() { return }
        if packLandscape || packPortrait, pauseForDelivery(pack: true) { return }
        let source = packSource
        let snapshot = source.snapshot
        let wantCover = packCover
        let wantSRT = packSRT && !snapshot.subtitles.isEmpty
        let wantChapters = packChapters && hasChapters
        let landscape = packLandscape
        let portrait = packPortrait
        let save = saveToPhotos
        // サムネは選んだ向きごとに、その向きの動画と同じ形(縦は作品が 9:16 でなければぼかし背景)のコマから作る
        // (作品と違う向きでも、まん中を切り抜いて引き伸ばさない)。動画を選んでいなければ、いまの作品の向きで 1 枚
        var coverSizes: [(name: String, size: CGSize, snapshot: ProjectSnapshot)] = []
        if portrait {
            coverSizes.append((name: "thumbnail_vertical.jpg", size: CGSize(width: 1080, height: 1920),
                               snapshot: Self.packSnapshot(snapshot, portrait: true)))
        }
        if landscape {
            coverSizes.append((name: "thumbnail.jpg", size: CGSize(width: 1280, height: 720),
                               snapshot: Self.packSnapshot(snapshot, portrait: false)))
        }
        if coverSizes.isEmpty {
            let size = outputAspect < 1 ? CGSize(width: 1080, height: 1920) : CGSize(width: 1280, height: 720)
            coverSizes.append((name: "thumbnail.jpg", size: size, snapshot: snapshot))
        }
        let covers = coverSizes
        // 縦と横の両方を作るときは 2 本分の空きが要る
        recomputeEstimate()
        let videoCount: Int64 = (landscape ? 1 : 0) + (portrait ? 1 : 0)
        if videoCount > 0, let estimate, estimate.availableBytes < estimate.requiredBytes * videoCount {
            let need = max(0, estimate.requiredBytes * videoCount - estimate.availableBytes)
            packMessage = String(localized: "空き容量が足りません。あと ") + StorageEstimator.formatBytes(need) + String(localized: " 空けてください")
            return
        }
        packOrigin = source
        preparingPack = true
        let chapterText = wantChapters ? project.chapterListText() : ""
        packFiles = []
        packError = nil
        packAwaitingVideos = false
        packMessage = String(localized: "作成中…")
        Task { @MainActor in
            defer { preparingPack = false }
            var files: [URL] = []
            // 1 つ作れなくても、ほかのファイルは作る(理由は上書きせずにまとめて出す)
            var errors: [String] = []
            var directory: URL?
            do {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.dateFormat = "yyyyMMdd_HHmmss"
                let dir = try ExportManager.exportsDirectory()
                    .appendingPathComponent("Pack_\(formatter.string(from: Date()))", isDirectory: true)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                directory = dir
            } catch {
                errors.append(error.localizedDescription)
            }
            if let dir = directory {
                if wantCover {
                    for cover in covers {
                        do {
                            let image = try await CoverRenderer.render(snapshot: cover.snapshot, cover: cover.snapshot.cover,
                                                                       size: cover.size)
                            if let data = image.jpegData(compressionQuality: 0.9) {
                                let url = dir.appendingPathComponent(cover.name)
                                try data.write(to: url, options: .atomic)
                                files.append(url)
                            }
                        } catch {
                            errors.append(error.localizedDescription)
                        }
                    }
                }
                if wantSRT {
                    do {
                        let text = SRTCodec.encode(snapshot.subtitles, useTranslation: false, bilingual: false)
                        let url = dir.appendingPathComponent("subtitles.srt")
                        try text.write(to: url, atomically: true, encoding: .utf8)
                        files.append(url)
                    } catch {
                        errors.append(error.localizedDescription)
                    }
                }
                if wantChapters {
                    do {
                        let url = dir.appendingPathComponent("chapters.txt")
                        try chapterText.write(to: url, atomically: true, encoding: .utf8)
                        files.append(url)
                    } catch {
                        errors.append(error.localizedDescription)
                    }
                }
            }
            if !errors.isEmpty {
                packError = String(localized: "ファイルを作れませんでした: \(errors.joined(separator: " / "))")
            }
            packFiles = files
            if landscape && portrait {
                exporter.startDual(snapshot: snapshot, saveToPhotos: save, source: source)
            } else if landscape {
                exporter.start(snapshot: Self.packSnapshot(snapshot, portrait: false), saveToPhotos: save, source: source)
            } else if portrait {
                exporter.start(snapshot: Self.packSnapshot(snapshot, portrait: true), saveToPhotos: save, source: source)
            }
            if landscape || portrait {
                if exporter.isRunning {
                    // 書き出しが終わったら、できた動画を「ファイルを送る」に足して結果を出す(finishPackVideos)
                    packAwaitingVideos = true
                    packMessage = files.isEmpty
                        ? nil
                        : String(localized: "\(files.count) 個のファイルができました。動画は書き出し中です。")
                } else {
                    // 動画の書き出しを始められなかった(空き容量が足りないなど)
                    finishPackVideos()
                }
            } else {
                packMessage = files.isEmpty ? nil : String(localized: "\(files.count) 個のファイルができました。")
            }
        }
    }

    /// SNS パックの動画の書き出しが終わったら(完了・失敗・中止)、できた動画を「ファイルを送る」に足して結果を出す
    private func finishPackVideos() {
        guard !exporter.isRunning else { return }
        packAwaitingVideos = false
        switch exporter.state {
        case .finished:
            for url in exporter.lastRunOutputURLs where !packFiles.contains(url) {
                packFiles.append(url)
            }
            packMessage = String(localized: "\(packFiles.count) 個のファイルができました。")
        case .failed:
            packMessage = packFiles.isEmpty
                ? String(localized: "動画を書き出せませんでした。理由は前の画面に出ています。")
                : String(localized: "\(packFiles.count) 個のファイルはできましたが、動画は書き出せませんでした。理由は前の画面に出ています。")
        case .cancelled:
            packMessage = packFiles.isEmpty
                ? String(localized: "動画の書き出しを止めました。")
                : String(localized: "\(packFiles.count) 個のファイルはできましたが、動画の書き出しは止めました。")
        default:
            packMessage = nil
        }
    }

    /// SNS パック(縦横同時)の縦 9:16・横 16:9 の形。縦は、作品が 9:16 でなければぼかし背景で全体を見せる
    /// (9:16 の作品は収め方をそのままにして、編集画面と同じ画にする。ExportManager.startDualOnMain と同じ)
    private static func packSnapshot(_ snapshot: ProjectSnapshot, portrait: Bool) -> ProjectSnapshot {
        var adjusted = snapshot
        if portrait {
            if snapshot.canvas.aspect != .portrait9x16 {
                adjusted.canvas.scaling = .fitBlur
            }
            adjusted.canvas.aspect = .portrait9x16
        } else {
            adjusted.canvas.aspect = .landscape16x9
        }
        // モザイクは画面に対する位置で持っているので、向きを変えた 1 本では映像に合わせて置き直す(顔から外れないように)
        adjusted.textClips = MosaicRemap.remapped(snapshot.textClips, from: snapshot, to: adjusted)
        return adjusted
    }

    /// 音声だけを書き出す。プランの長さの上限は動画と同じにかける(画質の上限は関係ないので、いちばん低い画質で確かめる)
    private func startAudioOnlyExport() {
        blockedExport = .audio
        if let block = plans.exportBlock(resolution: .hd720, duration: timelineDuration) {
            planBlock = block
            return
        }
        let snapshot = project.snapshot()
        exporter.startAudioOnly(snapshot: snapshot, source: ExportSource(projectID: projectID, snapshot: snapshot))
    }

    private var extrasSection: some View {
        Section {
            Button {
                startAudioOnlyExport()
            } label: {
                Label("音声だけ書き出す", systemImage: "waveform")
            }
                .disabled(project.isEmpty || exporter.isRunning || preparingPack)

            Button {
                withAnimation {
                    showGIFPanel.toggle()
                }
            } label: {
                HStack {
                    Label("GIFで書き出す", systemImage: "photo.stack")
                    Spacer()
                    Image(systemName: showGIFPanel ? "chevron.up" : "chevron.down")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(project.isEmpty)

            if showGIFPanel {
                gifPanel
            }

            Button {
                copyChapterList()
            } label: {
                Label("チャプター一覧をコピー", systemImage: "list.number")
            }
            .disabled(!hasChapters)

            if isFinishedWithOutput, !exporter.isRunning, let url = exporter.lastOutputURL, !lastOutputIsVideo {
                ShareLink(item: url) {
                    Label("書き出した音声を送る・保存", systemImage: "square.and.arrow.up")
                }
            }
        }
        .listRowBackground(exportRowBackground)
    }

    @ViewBuilder
    private var gifPanel: some View {
        Picker("範囲", selection: $gifRangeMode) {
            ForEach(ExportGIFRange.allCases) { range in
                Text(range.displayName).tag(range)
            }
        }
        .pickerStyle(.segmented)
        .onChange(of: gifRangeMode) {
            if gifRangeMode == .marker, gifMarkerID == nil {
                gifMarkerID = gifMarkers.first?.id
            }
            if gifRangeMode == .custom, gifEndText.isEmpty {
                gifEndText = exportSecondsText(min(timelineDuration, 5))
            }
        }

        switch gifRangeMode {
        case .whole:
            EmptyView()
        case .marker:
            if gifMarkers.isEmpty {
                Text("マーカーがありません。編集画面の「マーカー」で区間の始まりにマーカーを付けてください。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Picker("始まりのマーカー", selection: $gifMarkerID) {
                    ForEach(gifMarkers) { marker in
                        Text("\(exportDurationString(marker.time)) \(marker.name.isEmpty ? marker.kind.displayName : marker.name)")
                            .tag(marker.id as UUID?)
                    }
                }
            }
        case .custom:
            HStack {
                Text("開始(秒)")
                Spacer()
                TextField("0", text: $gifStartText)
                    .keyboardType(.decimalPad)
                    .focused($gifFieldFocused)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 110)
            }
            HStack {
                Text("終了(秒)")
                Spacer()
                TextField(exportSecondsText(timelineDuration), text: $gifEndText)
                    .keyboardType(.decimalPad)
                    .focused($gifFieldFocused)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 110)
            }
        }

        Text(gifRangeText)
            .font(.caption)
            .foregroundStyle(gifRange == nil ? VM.Palette.danger : Color.secondary)

        Picker("フレームレート", selection: $gifFPS) {
            ForEach([8, 10, 12, 15], id: \.self) { fps in
                Text("\(fps) コマ/秒").tag(fps)
            }
        }
        Picker("横幅", selection: $gifMaxWidth) {
            ForEach([320, 480, 640], id: \.self) { width in
                Text("\(width) px").tag(width)
            }
        }

        if gifTask != nil {
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: min(max(gifProgress, 0), 1))
                HStack {
                    Text("GIF を作成中… \(Int((min(max(gifProgress, 0), 1) * 100).rounded()))%")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("キャンセル", role: .destructive) {
                        gifTask?.cancel()
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                }
            }
        } else {
            Button {
                startGIFExport()
            } label: {
                Label("GIFを作る", systemImage: "sparkles")
            }
            .disabled(project.isEmpty || gifRange == nil)
        }

        if let url = gifURL, let gifOrigin, gifOrigin == gifSource {
            ShareLink(item: url) {
                Label("GIFを送る・保存", systemImage: "square.and.arrow.up")
            }
        }
        if let gifError {
            Text(gifError)
                .font(.caption)
                .foregroundStyle(VM.Palette.danger)
        }
    }

    private func startGIFExport() {
        guard gifTask == nil, let range = gifRange else { return }
        // 前に作った GIF は消す(tmp に溜まらないように。GIFExporter でも作る前にフォルダを空にする)
        if let old = gifURL {
            try? FileManager.default.removeItem(at: old)
        }
        gifURL = nil
        gifOrigin = gifSource
        gifError = nil
        gifProgress = 0
        let snapshot = project.snapshot()
        let fps = gifFPS
        let width = CGFloat(gifMaxWidth)
        gifTask = Task { @MainActor in
            do {
                let url = try await GIFExporter.export(snapshot: snapshot,
                                                       start: range.start,
                                                       end: range.end,
                                                       fps: fps,
                                                       maxWidth: width,
                                                       progress: { value in
                                                           Task { @MainActor in
                                                               gifProgress = value
                                                           }
                                                       })
                if !Task.isCancelled {
                    gifURL = url
                }
            } catch is CancellationError {
                // キャンセル時は何もしない
            } catch GIFExporterError.unreadableMedia(let message) {
                // 読めない素材がある: 範囲や横幅を変えても直らないので、素材の名前と直し方の文だけを出す
                if !Task.isCancelled {
                    gifError = message
                }
            } catch {
                if !Task.isCancelled {
                    gifError = String(localized: "範囲を短くするか横幅を小さくして、もう一度「GIFを作る」を押してください。(詳細: ") + error.localizedDescription + ")"
                }
            }
            gifTask = nil
        }
    }

    private func copyChapterList() {
        UIPasteboard.general.string = project.chapterListText()
        showAlert(title: String(localized: "コピーしました"),
                  message: String(localized: "チャプター一覧をコピーしました。YouTube の概要欄などに貼り付けてください。"))
    }

    // MARK: 書き出し履歴

    /// 1 本目を書き出すまでは出さない。消すときは確認ダイアログで注意を出す
    @ViewBuilder
    private var historySection: some View {
        if !exporter.history.isEmpty {
            Section {
                ForEach(exporter.history) { record in
                    historyRow(record)
                }
                .onDelete { offsets in
                    // ファイルも消えるので、すぐには消さず確認してから(historyToDelete → confirmationDialog)
                    let records = exporter.history
                    historyToDelete = offsets.filter { $0 < records.count }.map { records[$0] }
                }
            } header: {
                Text("書き出した動画")
            }
            .listRowBackground(exportRowBackground)
        }
    }

    private func historyRow(_ record: ExportRecord) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(record.date.formatted(.relative(presentation: .named, unitsStyle: .wide)))
                    .font(VM.Font.label(.subheadline))
                Spacer()
                Text(exportDurationString(record.duration))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Text(record.canvasDescription)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 20) {
                ShareLink(item: record.url) {
                    Label("共有", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.borderless)
                .frame(minHeight: 44)
                Button {
                    openCompare(record)
                } label: {
                    Label("前回と比較", systemImage: "rectangle.split.2x1")
                }
                .buttonStyle(.borderless)
                .frame(minHeight: 44)
                .disabled(project.isEmpty)
                Spacer()
            }
            .font(.subheadline)
        }
        .padding(.vertical, 2)
    }

    private func openCompare(_ record: ExportRecord) {
        if player == nil, comparePlayer == nil {
            comparePlayer = PlayerController()
        }
        compareTarget = record
    }
}

// MARK: - 書き出す前の見本(作品の形のまま、最初のコマ)

private struct ExportPosterView: View {
    let project: EditorProject
    /// 出力の幅 / 高さ
    let aspect: CGFloat

    @State private var image: UIImage?

    private var boxSize: CGSize {
        let a = max(aspect, 0.1)
        if a < 1 {
            return CGSize(width: 220 * a, height: 220)
        }
        let width = min(280, 200 * a)
        return CGSize(width: width, height: width / a)
    }

    var body: some View {
        let size = boxSize
        RoundedRectangle(cornerRadius: BrandStyle.Radius.card)
            .fill(BrandStyle.surface)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "film")
                        .font(.title)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: BrandStyle.Radius.card))
            .accessibilityHidden(true)
            .task(id: project.clips.first?.id) {
                await load()
            }
    }

    private func load() async {
        guard let location = project.locate(timelineTime: 0), location.index < project.clips.count else {
            image = nil
            return
        }
        let clip = project.clips[location.index]
        image = await DocumentaryPreviewSource.frame(clip: clip, sourceTime: location.sourceTime)
    }
}

// MARK: - 完成した動画(くり返し再生。タップで音のオン / オフ)

private struct FinishedVideoPreview: View {
    let url: URL

    @State private var player: AVQueuePlayer?
    @State private var looper: AVPlayerLooper?
    /// 幅 / 高さ(読み込むまでは縦)
    @State private var aspect: CGFloat = 9.0 / 16.0
    @State private var isMuted = true

    private var boxSize: CGSize {
        let a = max(aspect, 0.1)
        if a < 1 {
            return CGSize(width: 320 * a, height: 320)
        }
        let width: CGFloat = 300
        return CGSize(width: width, height: width / a)
    }

    var body: some View {
        let size = boxSize
        ZStack(alignment: .bottomTrailing) {
            Color.black
            if let player {
                PreviewPlayerLayerView(player: player)
            }
            Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(Color.black.opacity(0.5), in: Circle())
                .padding(8)
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: BrandStyle.Radius.card))
        .contentShape(Rectangle())
        .onTapGesture {
            isMuted.toggle()
            player?.isMuted = isMuted
        }
        .accessibilityElement()
        .accessibilityLabel(isMuted ? Text("音を出す") : Text("音を消す"))
        .accessibilityAddTraits(.isButton)
        .frame(maxWidth: .infinity)
        .task(id: url) {
            await load()
        }
        .onAppear { player?.play() }
        .onDisappear { player?.pause() }
    }

    private func load() async {
        player?.pause()
        let asset = AVURLAsset(url: url)
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let info = try? await track.load(.naturalSize, .preferredTransform) {
            let rect = CGRect(origin: .zero, size: info.0).applying(info.1)
            let w = abs(rect.width)
            let h = abs(rect.height)
            if w > 0, h > 0 { aspect = w / h }
        }
        guard !Task.isCancelled else { return }
        let queue = AVQueuePlayer()
        queue.isMuted = isMuted
        looper = AVPlayerLooper(player: queue, templateItem: AVPlayerItem(asset: asset))
        player = queue
        queue.play()
    }
}
