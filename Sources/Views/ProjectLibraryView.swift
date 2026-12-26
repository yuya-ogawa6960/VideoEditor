import SwiftUI
import UIKit
import UniformTypeIdentifiers
import Photos

// =====================================================================
// プロジェクト一覧(CapCut のホーム画面に相当)と、一覧 ⇄ 編集画面を切り替えるルート。
// プロジェクトを別の端末に送る(.videomania パッケージ)/ 受け取るのもここから行う(ProjectPackage)。
// =====================================================================

// MARK: - ルート

/// アプリのルート。プロジェクトを開いていなければ一覧、開いていれば編集画面(ContentView)
struct RootView: View {
    @State private var openProjectID: UUID?
    @State private var initialPicker: MediaPickKind?
    /// 使い方の統計を送るかを初回に聞く
    @State private var showAnalyticsPrompt = false
    /// 開いたときの動画の置き場所(閉じるときに変わっていれば、次の「新しいプロジェクト」に使う)
    @State private var openedMediaMode: ProjectMediaMode = .appCopy
    /// 「ファイル」アプリや AirDrop から開かれた .videomania(一覧が表示されたら読み込む)
    @State private var openedPackageURL: URL?
    /// 「新しいプロジェクト」で作って開いたプロジェクト。何も入れずに閉じたら一覧から消す
    @State private var freshProjectID: UUID?
    /// Apple Intelligence に対応している端末で使えなくなったときの、言語の注意(AppleIntelligenceCheck)
    @State private var showAppleIntelligenceNotice = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            // 画面が入れ替わる間に見える色(明るい見た目で黒く光らないように)
            (VM.skin == .standard ? VM.Palette.preview : VM.Palette.background)
                .ignoresSafeArea()

            if let projectID = openProjectID {
                ContentView(projectID: projectID, initialPicker: initialPicker, onClose: { wasImporting in
                    // 編集画面の「設定」で動画の置き場所を変えていたら、次に作るプロジェクトもそれにする
                    if let mode = ProjectLibrary.shared.project(id: projectID)?.effectiveMediaMode, mode != openedMediaMode {
                        NewProjectMediaMode.last = mode
                    }
                    let wasFresh: Bool = freshProjectID == projectID
                    freshProjectID = nil
                    openProjectID = nil
                    if wasFresh, Self.isUntouched(projectID) {
                        // 空のまま戻ったプロジェクトは残さず、広告も出さない。
                        // ただし動画・写真の取り込み中に閉じたものは、まだ中身が書き込まれていないだけなので消さない
                        if !wasImporting {
                            ProjectLibrary.shared.delete(id: projectID)
                        }
                    } else if !ProjectStore.isUnreadable(projectID: projectID) {
                        // 保存ファイルが読めずに開けなかったプロジェクトから戻ったときは、広告を出さない
                        AdsManager.shared.showInterstitial(.projectClosed)
                    }
                })
                .id(projectID)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            } else {
                ProjectLibraryView(openedPackageURL: $openedPackageURL, onOpen: { meta, isFresh, picker in
                        initialPicker = isFresh ? picker : nil
                    openedMediaMode = meta.effectiveMediaMode
                    freshProjectID = isFresh ? meta.id : nil
                    openProjectID = meta.id
                    Analytics.shared.track("project_open")
                })
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: openProjectID)
        // .videomania をタップして開かれたとき。編集中なら、一覧に戻ったときに受け取る
        .onOpenURL { url in
            // TikTok への投稿から戻ってきたとき(TikTokShare)
            if !url.isFileURL && TikTokShare.handleOpenURL(url) { return }
            guard url.isFileURL, url.pathExtension.lowercased() == ProjectPackage.packageExtension else { return }
            openedPackageURL = url
        }
        // TikTok の戻り先がユニバーサルリンクのとき
        .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
            _ = TikTokShare.handleOpenURL(activity.webpageURL)
        }
        // 使い方の統計は、初回に聞いてから送る(匿名でも同意が要る)。設定でいつでも変えられる
        .alert("使い方の統計を送信しますか?", isPresented: $showAnalyticsPrompt) {
            Button("送信する") {
                Analytics.shared.isEnabled = true
                UserDefaults.standard.set(true, forKey: Analytics.askedKey)
            }
            Button("送信しない") {
                Analytics.shared.isEnabled = false
                UserDefaults.standard.set(true, forKey: Analytics.askedKey)
            }
        } message: {
            Text("使った機能・動作の重さ・異常終了の情報を、機種・OS・言語とともに匿名で送ります。")
        }
        // 対応している端末で Apple Intelligence が使えなくなった(オフ、または iPhone と Siri の言語が違う)
        .alert("Apple Intelligence が使えません", isPresented: $showAppleIntelligenceNotice) {
            Button("OK") {
                AppleIntelligenceCheck.markLanguageNoticeShown()
            }
            Button("今後表示しない") {
                AppleIntelligenceCheck.suppressLanguageNotice()
            }
        } message: {
            Text("この iPhone は Apple Intelligence に対応していますが、今は使えない状態です。次の言語の設定を確かめてください。\n\n・iPhone の言語と Siri の言語を同じにする(設定 →「一般」→「言語と地域」、設定 →「Siri」→「言語」)\n・どちらも Apple Intelligence が対応している言語(日本語・英語など)にする\n\n使えるようになるまで、字幕の AI 仕上げなど、端末内の AI を使う機能は動きません。")
        }
        // 広告(トラッキングの確認 → AdMob の開始 → 広告の読み込み)
        .task {
            if !UserDefaults.standard.bool(forKey: Analytics.askedKey) {
                showAnalyticsPrompt = true
            } else {
                checkAppleIntelligence()
            }
            await AdsManager.shared.start()
        }
        .onChange(of: scenePhase) { _, phase in
            // バックグラウンドに回ったら、まとめ書き待ちの保存をすぐに書き出す
            if phase == .background {
                ProjectStore.flushAll()
                ProjectLibrary.shared.flush()
            }
            // アプリに戻ってきたら、共有で受け取った動画・写真がないか見る(一覧・編集画面がそれぞれ確認を出す)
            if phase == .active {
                IncomingMediaCenter.shared.refresh()
                // 統計の確認と重ならないように、そちらが出ていないときだけ
                if !showAnalyticsPrompt { checkAppleIntelligence() }
            }
        }
        // 統計の確認を閉じたあと(初回)にも見る
        .onChange(of: showAnalyticsPrompt) { _, showing in
            if !showing { checkAppleIntelligence() }
        }
    }

    /// Apple Intelligence に対応している端末で使えなくなっていたら、言語の注意を知らせる(使えない間に 1 回だけ)
    private func checkAppleIntelligence() {
        guard !showAppleIntelligenceNotice, AppleIntelligenceCheck.shouldShowLanguageNotice() else { return }
        showAppleIntelligenceNotice = true
    }

    /// クリップも、ほかの要素(キャプション・テキスト・BGM など)も入っていない。
    /// 写真ライブラリの動画を読み込み中のもの(保存ファイルに参照がある)は空とみなさない。
    /// 保存ファイルが読めないもの・素材ファイルが見つからない項目を残しているものも、中身があるかもしれないので空とみなさない(消さない)
    private static func isUntouched(_ projectID: UUID) -> Bool {
        if let meta = ProjectLibrary.shared.project(id: projectID), meta.clipCount > 0 { return false }
        guard ProjectStore.photoReferences(projectID: projectID).isEmpty else { return false }
        // 「台本から作る」で台本だけ書いたプロジェクトも残す(台本の下書きはプロジェクトのフォルダにある)
        guard !ScriptWriterDraft.exists(projectID: projectID) else { return false }
        let s: ProjectSnapshot
        switch ProjectStore.open(projectID: projectID) {
        case .notFound:
            return true
        case .unreadable:
            return false
        case .loaded(let snapshot, let missingMediaItems):
            guard missingMediaItems.isEmpty else { return false }
            s = snapshot
        }
        return s.clips.isEmpty && s.subtitles.isEmpty && s.titleCards.isEmpty && s.lowerThirds.isEmpty
            && s.overlays.isEmpty && s.narration.isEmpty && s.textClips.isEmpty && s.drawings.isEmpty
            && s.markers.isEmpty && s.audio.bgmURL == nil
    }
}

// MARK: - 新しいプロジェクトの比率

/// 「新しいプロジェクト」で選ぶ比率。最後に選んだものを覚えておく(初期値は 9:16)
enum NewProjectAspect {
    private static let key = "project.newAspect"
    static let choices: [CanvasAspect] = [.portrait9x16, .landscape16x9, .square, .landscape4x3, .portrait3x4]

    static var last: CanvasAspect {
        get {
            let saved: CanvasAspect? = CanvasAspect(rawValue: UserDefaults.standard.string(forKey: key) ?? "")
            return EditorEntryPoints.initialAspect(saved)
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }
}

// MARK: - 新しいプロジェクトの動画の置き場所

/// 「新しいプロジェクト」に使う動画の置き場所。最後に使ったものを覚えておく(初期値はアプリに取り込む)。
/// 編集画面の「設定」→「動画の置き場所」で変えると、次に作るプロジェクトから使われる
enum NewProjectMediaMode {
    private static let key = "project.newMediaMode"

    static var last: ProjectMediaMode {
        get { ProjectMediaMode(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .appCopy }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }
}

// MARK: - 一覧

struct ProjectLibraryView: View {
    /// 「ファイル」アプリなどから開かれた .videomania。受け取りを始めたら nil に戻す
    @Binding var openedPackageURL: URL?
    /// 2 つ目は「新しいプロジェクト」で作ったばかりか(空のまま閉じたら消す)
    let onOpen: (ProjectMeta, Bool, MediaPickKind?) -> Void

    /// 送るプロジェクトのパッケージ(<名前>.videomania)の種類(project.yml の UTExportedTypeDeclarations)
    private static let packageType = UTType(exportedAs: "com.yuyaogawa6960.videomania.project", conformingTo: .package)

    private let library = ProjectLibrary.shared

    @State private var renameTarget: ProjectMeta?
    @State private var renameText = ""
    @State private var isRenaming = false

    @State private var deleteTarget: ProjectMeta?
    @State private var isDeleting = false
    /// 削除するプロジェクトにある、アプリのカメラで撮った動画(写真アプリに保存されていないので一緒に消える)
    @State private var deleteCameraTakes: [URL] = []
    /// 削除するプロジェクトに、ナレーション・効果音などアプリで録音・作成した音声があるか
    @State private var deleteHasRecordedAudio = false
    /// 削除の前に、撮った動画を写真に保存している間
    @State private var isSavingTakesBeforeDelete = false
    /// 入れられなかった素材があるパッケージ(このまま送るかを聞いている間)
    @State private var pendingShareURL: URL?
    @State private var pendingShareMissingCount = 0
    /// 「新しいプロジェクト」の動画の置き場所(比率のシートに出して変えられるようにする)
    @State private var newMediaMode: ProjectMediaMode = .appCopy

    // パッケージを送る / 受け取る
    @State private var isImporterPresented = false
    @State private var isImporting = false
    @State private var exportingMeta: ProjectMeta?
    @State private var exportProgress: Double = 0
    /// 送る準備ができて共有シートを出している間(閉じるまで、ほかの送る・受け取るを止める)
    @State private var isSharingPackage = false
    @State private var alertTitle = ""
    @State private var alertMessage: String?

    /// ドラッグ中の項目が一覧の上にあるか(落とすと新しいプロジェクト)
    @State private var dropTargeted = false
    /// 落とした動画・写真を受け取っている間(ほかの操作を止めて、読み込み中を出す)
    @State private var isLoadingDrop = false
    struct PartialDrop {
        let urls: [URL]
        let missing: Int

        init?(requested: Int, loaded: [URL]) {
            guard !loaded.isEmpty, loaded.count < requested else { return nil }
            urls = loaded
            missing = requested - loaded.count
        }
    }
    @State private var partialDrop: PartialDrop?
    /// 共有で受け取った動画・写真を「新しいプロジェクトで編集」するか聞く
    @State private var showIncomingPrompt = false
    @State private var incomingPromptCount = 0
    /// 「あとで」を選んだときに受け取っていた素材(同じ内容のままならもう聞かない)。
    /// 編集画面を開くと一覧は作り直されるので、@State ではなくアプリが動いている間だけ覚えておく
    @MainActor private static var postponedIncomingURLs: [URL] = []
    /// 共有で受け取った素材の確認を少し待ってから行う処理(広告やシートなどが閉じてから聞く)
    @State private var incomingCheckTask: Task<Void, Never>?
    @State private var incomingCheckAttempts = 0

    /// 「新しいプロジェクト」の比率を選ぶシート
    @State private var showAspectPicker = false
    /// シートで選んだ比率(閉じ終わってから作って開く)
    @State private var pickedAspect: CanvasAspect?
    @State private var selectedAspect = NewProjectAspect.last
    @State private var pickedSource: MediaPickKind?
    /// 「カメラで撮る」(CameraRecorderView)
    @State private var showCameraRecorder = false
    /// 「アプリの見た目」のシート(「その他」から開く)
    @State private var showsSkinSheet = false
    /// 自分で描いた大きな題名(SkinLargeTitle)が、スクロールで上に隠れたか
    @State private var titleIsHidden = false
    /// カメラで撮った動画(閉じ終わってから、その動画で新しいプロジェクトを作って開く)
    @State private var cameraClipURL: URL?

    /// iPhone の縦では 2 列。横向き・広い画面では列を増やす(カードは 16:9)
    private let columns = [
        GridItem(.adaptive(minimum: 160), spacing: VM.Space.m)
    ]

    init(openedPackageURL: Binding<URL?>, onOpen: @escaping (ProjectMeta, Bool, MediaPickKind?) -> Void) {
        self._openedPackageURL = openedPackageURL
        self.onOpen = onOpen
    }

    @ViewBuilder private var homeList: some View {
        if library.projects.isEmpty {
            // ロボットは残す(持ち主の好み)。その下に新規作成と、素材なしで試せるサンプル
            RobotWorkshop(clip: .emptyProjects)
            FirstMovieChoices(open: { onOpen($0, true, nil) }) {
                newProjectButton
            }
            SampleProjectButton { meta in
                // 未編集で戻っても、一覧と型の候補に保存済みの内容が出るようにする。
                let count = SampleProject.scenes.count
                library.touch(id: meta.id, duration: Double(count) * SampleProject.sceneSeconds, clipCount: count)
                onOpen(library.project(id: meta.id) ?? meta, false, nil)
            }
            // 明るい画面では、文字の色から作ったうすい面が灰色ににごるので、差し色から作る
            .tint(VM.skin == .cute ? VM.Palette.accent : VM.Palette.textPrimary)
            .buttonBorderShape(.roundedRectangle(radius: VM.Radius.button))
            HStack(spacing: VM.Space.s) { cameraProjectButton; scriptProjectButton }
        } else {
            VideoPatternHomeButton(onOpen: { meta, isNew in onOpen(meta, isNew, nil) })
            newProjectButton
            VM3SeriesButton()
                .tint(VM.Palette.accent)
            HStack(spacing: VM.Space.s) {
                cameraProjectButton
                scriptProjectButton
            }

            HStack(alignment: .firstTextBaseline) {
                Text("最近のプロジェクト")
                    .font(VM.Font.heading)
                    .foregroundStyle(VM.Palette.textPrimary)
                Spacer()
                Text("\(library.projects.count) 件")
                    .font(VM.Font.caption.monospacedDigit())
                    .foregroundStyle(VM.Palette.textSecondary)
                    .padding(.horizontal, VM.Space.s)
                    .padding(.vertical, VM.Space.xs)
                    .background(VM.Palette.surface, in: VM.pill)
            }
            .padding(.top, VM.Space.s)
            grid
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: VM.Space.m) {
                    if VM.skin != .standard, !SkinLargeTitle.fitsInBar { SkinLargeTitle(title: "プロジェクト") }
                    homeList
                }
                .padding(.horizontal, VM.Space.l)
                .padding(.top, VM.Space.s)
                .padding(.bottom, VM.Space.xxl)
                // ほかのお知らせ(ScrollView・NavigationStack に付けたもの)と別の View に付ける
                .alert("共有で受け取った動画・写真が \(incomingPromptCount)件あります", isPresented: $showIncomingPrompt) {
                    Button("新しいプロジェクトで編集") {
                        createProject(mediaMode: .appCopy, importingIncomingMedia: true)
                    }
                    Button("あとで", role: .cancel) {
                        Self.postponedIncomingURLs = IncomingMediaCenter.shared.pendingURLs
                    }
                } message: {
                    if !library.projects.isEmpty {
                        Text("既存のプロジェクトに追加するには「あとで」を押して、そのプロジェクトを開いてください。")
                    }
                }
            }
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 44 } action: { _, hidden in
                titleIsHidden = hidden
            }
            .sheet(isPresented: $showAspectPicker, onDismiss: {
                // シートが閉じ終わってから開く(閉じる途中で画面を切り替えない)
                guard let aspect = pickedAspect else { return }
                pickedAspect = nil
                let picker = pickedSource
                pickedSource = nil
                createProject(mediaMode: NewProjectMediaMode.last, aspect: aspect, picker: picker)
            }) {
            NewProjectAspectSheet(selected: $selectedAspect,
                                      mediaMode: newMediaMode,
                                      onChangeMediaMode: { mode in
                                          NewProjectMediaMode.last = mode
                                          newMediaMode = mode
                                  }) { aspect, picker in
                                  pickedSource = picker
                                  NewProjectAspect.last = aspect
                    pickedAspect = aspect
                    showAspectPicker = false
                }
            }
            .sheet(isPresented: $showsSkinSheet) { AppSkinSheet() }
            .fullScreenCover(isPresented: $showCameraRecorder, onDismiss: {
                // 閉じ終わってから、撮った動画で新しいプロジェクトを作って開く(落とした動画・写真と同じ道で取り込む。
                // 撮影は Media フォルダへ移して取り込み、取り込めなかったときは消さずに残して編集画面がどうするか聞く)
                guard let url = cameraClipURL else { return }
                cameraClipURL = nil
                createProject(mediaMode: .appCopy, droppedMedia: [url], aspect: NewProjectAspect.last)
            }) {
                CameraRecorderView(aspect: NewProjectAspect.last) { url in
                    cameraClipURL = url
                }
            }
            .vmScreenBackground()
            // ほかのアプリから動画・写真を落とすと、新しいプロジェクトを作って取り込む
            .onDrop(of: MediaDrop.types, isTargeted: $dropTargeted) { providers in
                handleDrop(providers)
            }
            .overlay {
                if dropTargeted, !isPackageBusy {
                    MediaDropHighlight(title: String(localized: "新しいプロジェクトで編集"))
                        .padding(VM.Space.s)
                }
            }
            // 受け取っている間は一覧を触れないようにする(途中でほかのプロジェクトを開かないように)
            .overlay {
                if isLoadingDrop || isSavingTakesBeforeDelete {
                    ZStack {
                        VM.Palette.preview.opacity(0.5).ignoresSafeArea()
                        ProgressView()
                            .controlSize(.large)
                            .tint(VM.Palette.robot)
                            .vmOnVideo()
                    }
                }
            }
            .background {
                Color.clear.alert("一部の素材を取り込めませんでした", isPresented: Binding(
                    get: { partialDrop != nil },
                    set: { if !$0 { partialDrop = nil } }
                ), presenting: partialDrop) { batch in
                    Button("読み込めた素材で続ける") {
                        createProject(mediaMode: .appCopy, droppedMedia: batch.urls)
                    }
                    Button("キャンセル", role: .cancel) {
                        MediaDrop.remove(batch.urls)
                    }
                } message: { batch in
                    Text("\(batch.missing)件を読み込めませんでした。残りの\(batch.urls.count)件で作りますか？")
                }
            }
            .navigationTitle("プロジェクト")
            // 標準の見た目以外では、大きな題名を SkinLargeTitle で描く(下の .toolbar。iOS 25 までは一覧のいちばん上に並べ、
            // バーの小さな題名は、それが隠れたら出す)
            .navigationBarTitleDisplayMode(VM.skin == .standard || SkinLargeTitle.fitsInBar ? .automatic : .inline)
            // 画面の下にバナー広告(広告が届く前から同じ高さで場所を取り、届かなければ閉じる。BannerAdView.swift)
            .safeAreaInset(edge: .bottom) {
                BannerAdSlot()
            }
            // 書き出し中に一覧へ戻っても、書き出しが続いていることと進み具合が分かるようにする(編集画面の上と同じ帯。
            // 書き出していないときは高さ 0)。ここからは書き出し画面を開けないので、本体は押せない(■ で止められる)
            .safeAreaInset(edge: .top, spacing: 0) {
                ExportProgressBanner()
                    .frame(maxWidth: .infinity)
            }
            .toolbarBackground(VM.Palette.background, for: .navigationBar)
            .toolbarColorScheme(VM.skin.colorScheme, for: .navigationBar)
            .toolbar {
                if VM.skin != .standard {
                    if #available(iOS 26.0, *) {
                        ToolbarItem(placement: .largeTitle) {
                            SkinLargeTitle(title: "プロジェクト")
                        }
                        // スクロールで小さくなったときの題名
                        ToolbarItem(placement: .title) {
                            Text("プロジェクト")
                                .font(VM.Font.heading)
                                .foregroundStyle(VM.Palette.textPrimary)
                        }
                    } else {
                        ToolbarItem(placement: .principal) {
                            Text("プロジェクト")
                                .font(VM.Font.heading)
                                .foregroundStyle(VM.Palette.textPrimary)
                                .opacity(titleIsHidden ? 1 : 0)
                                .accessibilityHidden(!titleIsHidden)
                        }
                    }
                }
                ToolbarItem(placement: .topBarLeading) {
                    // ポイントのサーバーが無いビルド(準備中)では出さない
                    if AccountService.shared.isAvailable {
                        NavigationLink {
                            AccountPointsView()
                        } label: {
                            // サインイン前は星のアイコンだけ(登録が要るように見せない)
                            AccountPointsSummaryLabel(iconOnlyWhenSignedOut: true)
                                .loadingPointsIfNeeded()
                                .labelStyle(.titleAndIcon)
                                .font(VM.Font.time)
                        }
                        .accessibilityLabel("アカウントとポイント")
                        .accessibilityValue(AccountService.shared.points.map { String(localized: "\($0)ポイント") } ?? "")
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    NavigationLink {
                        AppSettingsView()
                    } label: {
                        Label("設定", systemImage: "gearshape")
                            .vmBarIcon()
                    }
                    .accessibilityLabel("設定")
                    Menu {
                        Button {
                            showsSkinSheet = true
                        } label: {
                            Label("アプリの見た目を変える", systemImage: "paintpalette")
                        }
                        Button {
                            isImporterPresented = true
                        } label: {
                            Label("別の端末から受け取る", systemImage: "square.and.arrow.down")
                        }
                        .disabled(isPackageBusy)
                    } label: {
                        Label("その他", systemImage: "ellipsis.circle")
                            .vmBarIcon()
                    }
                    .accessibilityLabel("その他")
                }
            }
            .fileImporter(isPresented: $isImporterPresented,
                          allowedContentTypes: [Self.packageType, .folder, .package, .item],
                          allowsMultipleSelection: false) { result in
                handlePackageImport(result)
            }
            .onChange(of: openedPackageURL, initial: true) { _, _ in
                importOpenedPackageIfReady()
            }
            .onChange(of: isPackageBusy) { _, busy in
                importOpenedPackageIfReady()
                if !busy { scheduleIncomingCheck() }
            }
            // 共有で受け取った動画・写真がないか見る(編集画面から戻ったときの広告などが閉じるのを少し待つ)
            .onAppear {
                IncomingMediaCenter.shared.refresh()
                scheduleIncomingCheck()
            }
            .onDisappear {
                incomingCheckTask?.cancel()
                incomingCheckTask = nil
            }
            .onChange(of: IncomingMediaCenter.shared.pendingURLs) { _, _ in
                scheduleIncomingCheck()
            }
            .onChange(of: alertMessage) { _, message in
                if message == nil { scheduleIncomingCheck() }
            }
            .alert(alertTitle, isPresented: Binding(
                get: { alertMessage != nil },
                set: { if !$0 { alertMessage = nil } }
            )) {
                Button("OK", role: .cancel) { }
            } message: {
                Text(alertMessage ?? "")
            }
            // 入れられなかった素材があるときは、共有シートを出す前に聞く(ほかのお知らせと別の View に付ける)
            .background {
                Color.clear
                    .alert(String(localized: "入れられなかった素材があります"), isPresented: Binding(
                        get: { pendingShareURL != nil },
                        set: { if !$0 { pendingShareURL = nil } }
                    )) {
                        Button("このまま送る") {
                            guard let url = pendingShareURL else { return }
                            pendingShareURL = nil
                            // お知らせが閉じ終わってから共有シートを出す(閉じるまでは、ほかの送る・受け取るを止めておく)
                            isSharingPackage = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                                sharePackage(url)
                            }
                        }
                        Button("送らない", role: .cancel) {
                            pendingShareURL = nil
                        }
                    } message: {
                        Text(String(localized: "\(pendingShareMissingCount) 個の素材をパッケージに入れられませんでした(写真ライブラリの動画を iCloud から取り出せない・写真へのアクセスが許可されていない・素材のファイルが見つからない、など)。このまま送ると、受け取った端末ではその素材が抜けます。"))
                    }
            }
            .overlay {
                if isImporting || exportingMeta != nil {
                    packageProgressOverlay
                }
            }
        }
        .vmScheme()
        .alert("名前を変更", isPresented: $isRenaming) {
            TextField("プロジェクト名", text: $renameText)
            Button("キャンセル", role: .cancel) {
                renameTarget = nil
            }
            Button("保存") {
                if let target = renameTarget {
                    library.rename(id: target.id, to: renameText)
                }
                renameTarget = nil
            }
        }
        .confirmationDialog(deleteTitle, isPresented: $isDeleting, titleVisibility: .visible) {
            if !deleteCameraTakes.isEmpty {
                Button("撮った動画を写真に保存してから削除") {
                    if let target = deleteTarget {
                        saveTakesThenDelete(target, takes: deleteCameraTakes)
                    }
                    deleteTarget = nil
                }
            }
            Button("削除", role: .destructive) {
                if let target = deleteTarget {
                    deleteProject(target)
                }
                deleteTarget = nil
            }
            Button("キャンセル", role: .cancel) {
                deleteTarget = nil
            }
        } message: {
            Text(deleteMessage)
        }
    }

    private var deleteTitle: String {
        String(localized: "「\(deleteTarget?.name ?? "")」を削除しますか?")
    }

    /// 削除の確認の説明。アプリの中にしか無いもの(カメラで撮った動画・録音した音声)が一緒に消えることを正しく伝える
    /// (前は「元の動画は消えません」とだけ出し、写真アプリに保存されていない撮影まで消えていた)
    private var deleteMessage: String {
        var lines: [String] = [String(localized: "元に戻せません。写真アプリや「ファイル」にある元の動画は消えません。")]
        if !deleteCameraTakes.isEmpty {
            lines.append(String(localized: "アプリのカメラで撮った動画 \(deleteCameraTakes.count) 本は写真アプリに保存されていないため、一緒に消えます。"))
        }
        if deleteHasRecordedAudio {
            lines.append(String(localized: "アプリで録音・作成したナレーションや効果音などの音声も消えます。"))
        }
        return lines.joined(separator: "\n")
    }

    /// プロジェクトを消し、そのプロジェクトだけが使っていた素材もすぐに片づける
    /// (前は一覧を開き直すまで容量が空かず、取り込んで 1 日以内の素材は翌日まで残っていた)
    private func deleteProject(_ meta: ProjectMeta) {
        let names: Set<String> = ProjectStore.mediaFileNames(projectID: meta.id)
        library.delete(id: meta.id)
        // 受け取りの途中は、受け取ったパッケージが同じ名前の素材を使い回すことがあるので、いつもの片づけ(1 日後)に任せる
        // 書き出し中も同じ(書き出している動画が使っている素材を、途中で消さない)
        guard !names.isEmpty, !isPackageBusy, !ExportManager.shared.isRunning else { return }
        Task.detached(priority: .utility) {
            ProjectStore.cleanUpUnusedMedia(ignoringAgeFor: names)
        }
    }

    /// アプリのカメラで撮った動画を写真ライブラリに保存してから(追加だけの許可)プロジェクトを消す。
    /// 1 本でも保存できなければ消さずに知らせる
    private func saveTakesThenDelete(_ meta: ProjectMeta, takes: [URL]) {
        guard !isSavingTakesBeforeDelete else { return }
        isSavingTakesBeforeDelete = true
        Task { @MainActor in
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else {
                isSavingTakesBeforeDelete = false
                showAlert(String(localized: "削除しませんでした"),
                          String(localized: "写真ライブラリへの保存が許可されていません。設定アプリで許可してから、もう一度お試しください。"))
                return
            }
            var failed = false
            for url in takes {
                do {
                    try await PHPhotoLibrary.shared().performChanges {
                        _ = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
                    }
                } catch {
                    failed = true
                }
            }
            isSavingTakesBeforeDelete = false
            if failed {
                showAlert(String(localized: "削除しませんでした"),
                          String(localized: "撮った動画を写真に保存できませんでした。プロジェクトはそのまま残しています。"))
                return
            }
            deleteProject(meta)
            showAlert(String(localized: "削除しました"),
                      String(localized: "撮った動画 \(takes.count) 本を写真アプリに保存してから、プロジェクトを削除しました。"))
        }
    }

    // MARK: 部品

    private var newProjectButton: some View {
        Button {
            // 比率を選んでから作る(動画の置き場所は最後に使ったもの。シートに出して、そこでも変えられる)
            guard !isPackageBusy else { return }
            newMediaMode = NewProjectMediaMode.last
            selectedAspect = NewProjectAspect.last
            pickedSource = nil
            pickedAspect = nil
            showAspectPicker = true
        } label: {
            HStack(spacing: VM.Space.s) {
                Image(systemName: "plus")
                    .font(VM.Font.title)
                Text("新しいプロジェクトを作る")
                    .font(VM.Font.heading)
            }
            .foregroundStyle(VM.Palette.onGlass)
            .frame(maxWidth: .infinity, minHeight: 40)
        }
        .buttonStyle(VMPrimaryButtonStyle(fullWidth: true))
        .accessibilityLabel("新しいプロジェクトを作る")
        .task {
            // 書き出し中は片づけをしない(書き出している動画が使っている素材や作業中のファイルを消さないように)。
            // 書き出しが終わるのを待ってから行う(この画面を離れたら、次に開いたときに行う)
            while ExportManager.shared.isRunning {
                try? await Task.sleep(for: .seconds(3))
                if Task.isCancelled { return }
            }
            // 前に送ったプロジェクトのパッケージ(素材のコピー入り)と GIF は、もう共有に使わないので消す
            // (この画面で新しく送る前に済むよう、先に行う)。古い SNS パックのフォルダ(Exports/Pack_…)もここで消す
            await Task.detached(priority: .utility) {
                ProjectPackage.cleanUpExportedPackages()
                try? FileManager.default.removeItem(at: GIFExporter.outputDirectory)
                ExportFileStore.cleanUpOldPackFolders()
            }.value
            // どのプロジェクトからも使われなくなった動画を消して容量を空ける(1 日以上前に取り込んだものだけ)
            _ = await Task.detached(priority: .utility) {
                ProjectStore.cleanUpUnusedMedia()
            }.value
        }
    }

    /// 「カメラで撮る」: 撮った動画で新しいプロジェクトを作る(比率は最後に選んだもの。素材はアプリ内にコピーする)
    private var cameraProjectButton: some View {
        Button {
            guard !isPackageBusy else { return }
            showCameraRecorder = true
        } label: {
            Label("カメラで撮る", systemImage: "camera")
                .font(VM.Font.caption.weight(.semibold))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(VMSecondaryButtonStyle(fullWidth: true))
        .accessibilityLabel("カメラで撮る")
    }

    /// 「台本から作る」: 新しいプロジェクト(比率・動画の置き場所は最後に選んだもの)を作り、開いたら AI 台本を出す。
    /// 台本を書いたら、ナレーション・キャプションとして入れるか、カメラのテレプロンプターで読みながら撮れる
    private var scriptProjectButton: some View {
        Button {
            guard !isPackageBusy else { return }
            createProject(mediaMode: NewProjectMediaMode.last, aspect: NewProjectAspect.last, startsWithScript: true)
        } label: {
            Label("台本から作る", systemImage: "text.badge.star")
                .font(VM.Font.caption.weight(.semibold))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(VMSecondaryButtonStyle(fullWidth: true))
        .accessibilityLabel("台本から作る")
    }

    /// importingIncomingMedia: 共有で受け取った動画・写真を編集するために作る(開いた編集画面が聞かずに取り込む)。
    /// aspect: 「新しいプロジェクト」で選んだ比率(縦はぼかし背景で収める)。このときだけ、空のまま閉じたら消す。
    /// startsWithScript: 開いたら AI 台本を出す(一覧の「台本から作る」)
    private func createProject(mediaMode: ProjectMediaMode, importingIncomingMedia: Bool = false,
                               droppedMedia: [URL]? = nil, aspect: CanvasAspect? = nil,
                               startsWithScript: Bool = false, picker: MediaPickKind? = nil) {
        let meta = library.create(mediaMode: mediaMode)
        if let aspect {
            var snapshot: ProjectSnapshot = EditorProject().snapshot()
            snapshot.canvas.aspect = aspect
            if aspect == .portrait9x16 {
                snapshot.canvas.scaling = .fitBlur
            }
            // カメラで撮影済みの素材がある場合は、従来どおり編集画面へ引き渡す。
            if !ProjectStore.saveNow(snapshot, projectID: meta.id), droppedMedia == nil {
                library.delete(id: meta.id)
                showAlert(String(localized: "新しいプロジェクトを保存できませんでした"),
                          String(localized: "端末の空き容量を確認して、もう一度作成してください。"))
                return
            }
        }
        Analytics.shared.track("project_create", ["media": String(describing: mediaMode)])
        if importingIncomingMedia {
            IncomingMediaCenter.shared.autoImportProjectID = meta.id
        }
        if let droppedMedia {
            DroppedMediaHandoff.set(droppedMedia, for: meta.id)
        }
        if startsWithScript {
            ScriptStartHandoff.set(for: meta.id)
        }
        let isFresh: Bool = aspect != nil && !importingIncomingMedia && droppedMedia == nil
        onOpen(meta, isFresh, startsWithScript ? nil : picker)
    }

    /// ほかのアプリから落とした動画・写真で新しいプロジェクトを作る(素材はアプリ内にコピーする)
    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard !providers.isEmpty, !isPackageBusy else { return false }
        isLoadingDrop = true
        Task { @MainActor in
            let urls = await MediaDrop.loadFiles(from: providers)
            isLoadingDrop = false
            guard !urls.isEmpty else {
                showAlert(String(localized: "追加できませんでした"), String(localized: "動画・写真のデータを取得できませんでした。"))
                return
            }
            if let batch = PartialDrop(requested: providers.count, loaded: urls) {
                partialDrop = batch
                return
            }
            createProject(mediaMode: .appCopy, droppedMedia: urls)
        }
        return true
    }

    // MARK: 共有で受け取った動画・写真

    /// 共有で受け取った動画・写真があれば「新しいプロジェクトで編集」するか聞く。
    /// プロジェクトを送る・受け取る途中やお知らせを出している間は終わってから(onChange で呼び直す)。
    /// 広告・シート・ダイアログなどを出している間は、少し待って確かめ直す
    private func checkIncomingMedia() {
        let urls: [URL] = IncomingMediaCenter.shared.pendingURLs
        guard !urls.isEmpty, !showIncomingPrompt, urls != Self.postponedIncomingURLs else { return }
        guard !isPackageBusy, alertMessage == nil else { return }
        if ScreenPresentation.isPresentingSomething {
            // 重ねて出せない(出せなかった確認が残ってしまう)ので、閉じてから聞く
            scheduleIncomingCheck(retry: true)
            return
        }
        incomingPromptCount = urls.count
        showIncomingPrompt = true
    }

    /// 少し待ってから checkIncomingMedia を呼ぶ。
    /// retry は何かを出していて聞けなかったときの確かめ直し(40 回、約 1 分まで。あとはアプリに戻ったときなどに呼び直す)
    private func scheduleIncomingCheck(retry: Bool = false) {
        if retry {
            incomingCheckAttempts += 1
            guard incomingCheckAttempts <= 40 else { return }
        } else {
            incomingCheckAttempts = 0
        }
        let delay: UInt64 = retry ? 1_500_000_000 : 800_000_000
        incomingCheckTask?.cancel()
        incomingCheckTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: delay)
            if Task.isCancelled { return }
            checkIncomingMedia()
        }
    }

    /// 0 件のとき: ロボットと一言、そのすぐ下に「新しいプロジェクト」(別の端末から受け取るのは右上の「その他」)
    private var emptyHint: some View {
        VStack(spacing: VM.Space.l) {
            // カメラの横で手を振って誘うロボット(AIWorkingOverlay.swift)
            RobotWorkshop(clip: .emptyProjects)
            Text("最初の動画を作ろう")
                .font(VM.Font.title)
                .foregroundStyle(VM.Palette.textPrimary)
            newProjectButton
                .padding(.top, VM.Space.s)
            HStack(spacing: VM.Space.s) {
                cameraProjectButton
                scriptProjectButton
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, VM.Space.xxl)
    }

    private var grid: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: VM.Space.l) {
            ForEach(library.projects) { meta in
                ProjectCardView(meta: meta,
                                thumbnailRevision: library.thumbnailRevision,
                                onOpen: { onOpen(meta, false, nil) },
                                onRename: { beginRename(meta) },
                                onDuplicate: {
                    if library.duplicate(id: meta.id) == nil {
                        showAlert(String(localized: "複製できませんでした"),
                                  String(localized: "元のプロジェクトは残っています。端末の空き容量を確認してから、もう一度複製してください。"))
                    }
                },
                                onExport: { exportPackage(meta) },
                                onDelete: { beginDelete(meta) })
            }
        }
    }

    private var packageProgressOverlay: some View {
        ZStack {
            VM.Palette.preview.opacity(0.55)
                .ignoresSafeArea()
            VStack(spacing: VM.Space.m) {
                if let meta = exportingMeta {
                    ProgressView(value: min(max(exportProgress, 0), 1))
                    Text("「\(meta.name)」を送る準備中… \(Int((min(max(exportProgress, 0), 1) * 100).rounded()))%")
                        .font(VM.Font.body.monospacedDigit())
                        .multilineTextAlignment(.center)
                } else {
                    ProgressView()
                    Text("プロジェクトを受け取り中…")
                        .font(VM.Font.body)
                }
            }
            .foregroundStyle(VM.Palette.textPrimary)
            .tint(VM.Palette.robot)
            .frame(maxWidth: .infinity)
            .vmCard()
            .frame(width: 280)
        }
    }

    // MARK: 操作

    private func beginRename(_ meta: ProjectMeta) {
        renameTarget = meta
        renameText = meta.name
        isRenaming = true
    }

    private func beginDelete(_ meta: ProjectMeta) {
        deleteTarget = meta
        deleteCameraTakes = ProjectStore.inAppCameraTakeURLs(projectID: meta.id)
        deleteHasRecordedAudio = ProjectStore.hasRecordedAudio(projectID: meta.id)
        isDeleting = true
    }

    private func showAlert(_ title: String, _ message: String) {
        alertTitle = title
        alertMessage = message
    }

    // MARK: パッケージを送る / 受け取る

    /// プロジェクトを <名前>.videomania(フォルダ形式)にまとめて、そのまま共有シートへ
    private func exportPackage(_ meta: ProjectMeta) {
        guard !isPackageBusy else { return }
        // まとめ書き待ちの保存があれば先に書く
        ProjectStore.flush(projectID: meta.id)
        exportingMeta = meta
        exportProgress = 0
        Task { @MainActor in
            do {
                let exported = try await ProjectPackage.export(projectID: meta.id, progress: { value in
                    Task { @MainActor in
                        exportProgress = value
                    }
                })
                exportingMeta = nil
                if exported.missingCount > 0 {
                    // 入れられなかった素材があれば、送る前に知らせる(このまま送るか、やめるかを選んでもらう)
                    pendingShareMissingCount = exported.missingCount
                    pendingShareURL = exported.url
                    return
                }
                sharePackage(exported.url)
            } catch {
                exportingMeta = nil
                showAlert(String(localized: "送る準備ができませんでした"),
                          String(localized: "端末の空き容量を確かめて、もう一度「別の端末に送る」を押してください。\n\n詳細: ") + error.localizedDescription)
            }
        }
    }

    /// まとめたパッケージを共有シート(AirDrop・「ファイル」に保存など)で送る
    private func sharePackage(_ url: URL) {
        // 共有シートを閉じるまでは、ほかの送る・受け取るを止めておく
        isSharingPackage = true
        let presented = PackageShare.present(url) {
            isSharingPackage = false
        }
        if !presented {
            isSharingPackage = false
            showAlert(String(localized: "送れませんでした"),
                      String(localized: "もう一度「別の端末に送る」を押してください。"))
        }
    }

    private func handlePackageImport(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            showAlert(String(localized: "ファイルを開けませんでした"),
                      String(localized: "もう一度「別の端末から受け取る」から選び直してください。\n\n詳細: ") + error.localizedDescription)
        case .success(let urls):
            guard let url = urls.first else { return }
            importPackage(from: url, removeAfterImport: false)
        }
    }

    private func importPackage(from url: URL, removeAfterImport: Bool) {
        isImporting = true
        Task { @MainActor in
            do {
                let imported = try await ProjectPackage.importPackage(from: url)
                let meta = imported.meta
                isImporting = false
                if removeAfterImport {
                    // 読み込んだので、受け取り用にコピーされたパッケージ(Documents/Inbox)は要らない
                    try? FileManager.default.removeItem(at: url)
                }
                var message = String(localized: "「\(meta.name)」を一覧に追加しました。タップすると開けます。")
                if !imported.missingFontNames.isEmpty {
                    // パッケージに入っておらず、この端末にも無いフォント(標準のフォントに変わることを伝える)
                    message += "\n\n" + String(localized: "この端末に無いフォントがあるため、標準のフォントで表示されます: \(imported.missingFontNames.joined(separator: "、"))")
                }
                showAlert(String(localized: "受け取りました"), message)
            } catch {
                isImporting = false
                showAlert(String(localized: "受け取れませんでした"), String(localized: "「別の端末に送る」で作った .videomania のファイルを選んでください。途中で壊れたときは送り直してもらってください。\n\n詳細: ") + error.localizedDescription)
            }
        }
    }

    /// 受け取り・送る準備・共有シート・落とした素材の受け取りのどれかが進行中
    private var isPackageBusy: Bool {
        isImporting || exportingMeta != nil || isSharingPackage || isLoadingDrop || partialDrop != nil || pendingShareURL != nil
            || isSavingTakesBeforeDelete
    }

    /// 「ファイル」アプリなどから開かれた .videomania を、ほかの送る・受け取るが終わっていれば受け取る
    private func importOpenedPackageIfReady() {
        guard let url = openedPackageURL, !isPackageBusy else { return }
        openedPackageURL = nil
        importPackage(from: url, removeAfterImport: Self.isInInbox(url))
    }

    /// AirDrop などで、このアプリの Documents/Inbox にコピーされて渡されたファイルか
    private static func isInInbox(_ url: URL) -> Bool {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let inbox = documents.appendingPathComponent("Inbox", isDirectory: true).resolvingSymlinksInPath().path
        return url.resolvingSymlinksInPath().path.hasPrefix(inbox + "/")
    }
}

// MARK: - 画面の上に何かを出しているか

/// 画面の上に何か(シート・アラート・ダイアログ・写真やファイルの選択・広告など)を出しているか。
/// 出している間は、共有で受け取った素材の確認を出さない(重ねて出せず、出せなかった確認が残ってしまうため)
@MainActor
enum ScreenPresentation {
    /// キーウインドウのルートの画面
    static var rootViewController: UIViewController? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)?
            .rootViewController
    }

    static var isPresentingSomething: Bool {
        rootViewController?.presentedViewController != nil
    }
}

// MARK: - パッケージ共有

/// まとめた .videomania を共有シート(AirDrop・「ファイル」に保存など)で別の端末に送る
@MainActor
private enum PackageShare {
    /// いちばん上の画面から共有シートを出す。閉じたら(送っても、やめても)onFinish を 1 回呼ぶ。出せなければ false
    static func present(_ url: URL, onFinish: @escaping () -> Void) -> Bool {
        guard var top = ScreenPresentation.rootViewController else { return false }
        while let presented = top.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in
            onFinish()
        }
        // iPad ではポップオーバーになるので、出す位置が要る
        if let popover = controller.popoverPresentationController {
            popover.sourceView = top.view
            popover.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 0, height: 0)
            popover.permittedArrowDirections = []
        }
        top.present(controller, animated: true)
        return true
    }
}

// MARK: - 比率を選ぶシート

/// 「新しいプロジェクト」を押したときの画面の形の選択(大きなアイコンを 3 つずつ並べる)
struct NewProjectAspectSheet: View {
    @Binding var selected: CanvasAspect
    /// 動画の置き場所(前のプロジェクトで変えたものが引き継がれるので、黙って使わずにここに出す)
    let mediaMode: ProjectMediaMode
    let onChangeMediaMode: (ProjectMediaMode) -> Void
    let onPick: (CanvasAspect, MediaPickKind?) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// 1 行に 3 つずつ並べる(選べる形が増えても行が増えるだけ。1 行に詰めると下の説明が入らない)
    private static let columns: [GridItem] = Array(repeating: GridItem(.flexible(), spacing: VM.Space.s), count: 3)

    var body: some View {
        // シートの高さ: タイルの行数 × 126pt + 置き場所の行(+ 注意)。大きな文字の設定では半分・全画面まで広げられるようにし、
        // 入りきらない分は中でスクロールする
        let rowCount: Int = (NewProjectAspect.choices.count + 2) / 3
        let sheetHeight: CGFloat = CGFloat(rowCount) * 126 + 330
        let detents: Set<PresentationDetent> = dynamicTypeSize.isAccessibilitySize
            ? [.medium, .large]
            : [.height(sheetHeight)]
        ScrollView(.vertical) {
            VStack(spacing: VM.Space.s) {
                Text("1. 動画の形を選ぶ　\(Self.ratioText(selected))")
                    .font(VM.Font.heading.monospacedDigit())
                    .foregroundStyle(VM.Palette.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                LazyVGrid(columns: Self.columns, spacing: VM.Space.s) {
                    ForEach(NewProjectAspect.choices) { aspect in
                        Button {
                            selected = aspect
                        } label: {
                            tile(aspect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Self.accessibilityName(aspect))
                        .accessibilityAddTraits(aspect == selected ? .isSelected : [])
                    }
                }
                Text("2. 動画や写真を選ぶ")
                    .font(VM.Font.heading)
                    .foregroundStyle(VM.Palette.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, VM.Space.xs)
                HStack(spacing: VM.Space.s) {
                    Button {
                        onPick(selected, .videos)
                    } label: {
                        Label("動画を選ぶ", systemImage: "video")
                            .frame(maxWidth: .infinity, minHeight: VM.Space.xl)
                    }
                    .buttonStyle(VMPrimaryButtonStyle(fullWidth: true))
                    Button {
                        onPick(selected, .photos)
                    } label: {
                        Label("写真を選ぶ", systemImage: "photo")
                            .frame(maxWidth: .infinity, minHeight: VM.Space.xl)
                    }
                    .buttonStyle(VMSecondaryButtonStyle(fullWidth: true))
                }
                Button(EditorEntryPoints.mixedTitle) { onPick(selected, .both) }
                    .font(VM.Font.body.weight(.medium))
                    .tint(VM.Palette.accent)
                    .frame(minHeight: 44)
                Button("ファイルやカメラから追加（次の画面）") { onPick(selected, nil) }
                    .font(VM.Font.body)
                    .tint(VM.Palette.textPrimary)
                    .frame(minHeight: 44)
                mediaModeRow
            }
            .padding(.horizontal, VM.Space.l)
            .padding(.top, VM.Space.xl)
            .padding(.bottom, VM.Space.s)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .presentationDetents(detents)
        .presentationDragIndicator(.visible)
        .presentationBackground(VM.Palette.background)
        .presentationCornerRadius(VM.Radius.sheet)
        .vmScheme()
    }

    /// 動画の置き場所(タップで変えられる)。保存方法に応じて説明を表示する
    private var mediaModeRow: some View {
        VStack(spacing: VM.Space.xs) {
            Menu {
                Button {
                    onChangeMediaMode(.appCopy)
                } label: {
                    Label(ProjectMediaMode.appCopy.displayName,
                          systemImage: mediaMode == .appCopy ? "checkmark" : "square.and.arrow.down")
                }
                Button {
                    onChangeMediaMode(.photoLibrary)
                } label: {
                    Label(ProjectMediaMode.photoLibrary.displayName,
                          systemImage: mediaMode == .photoLibrary ? "checkmark" : "photo.on.rectangle")
                }
            } label: {
                HStack(spacing: VM.Space.s) {
                    Image(systemName: mediaMode == .photoLibrary ? "photo.on.rectangle" : "square.and.arrow.down")
                    Text("動画の置き場所: \(mediaMode.displayName)")
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(VM.Font.toolLabel)
                }
                .font(VM.Font.caption.weight(.medium))
                .foregroundStyle(mediaMode == .photoLibrary ? VM.Palette.warning : VM.Palette.textPrimary)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            Group {
                if mediaMode == .photoLibrary {
                    Text("容量を節約できます。写真アプリで元の動画を消すと、このプロジェクトでも使えなくなります。")
                } else {
                    Text("iPhoneの容量を使いますが、写真アプリで元の動画を消しても編集を続けられます。")
                }
            }
            .font(VM.Font.caption)
            .foregroundStyle(VM.Palette.textSecondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .vmCard(padding: VM.Space.s)
    }

    private func tile(_ aspect: CanvasAspect) -> some View {
        let isSelected: Bool = aspect == selected
        return VStack(spacing: VM.Space.xs) {
            RoundedRectangle(cornerRadius: VM.Radius.small / 2, style: .continuous)
                .fill(isSelected ? VM.Palette.accent : VM.Palette.surfaceRaised)
                .overlay(
                    RoundedRectangle(cornerRadius: VM.Radius.small / 2, style: .continuous)
                        .strokeBorder(isSelected ? VM.Palette.accent : VM.Palette.textSecondary, lineWidth: 2)
                )
                .aspectRatio(aspect.ratio ?? 1, contentMode: .fit)
                .frame(width: 44, height: 44)
            Text(verbatim: Self.ratioText(aspect))
                .font(VM.Font.heading.monospacedDigit())
                .foregroundStyle(isSelected ? VM.Palette.accent : VM.Palette.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            // 形だけでは分かりにくいので、向きと主な使い道を言葉でも出す
            Text(Self.hintText(aspect))
                .font(VM.Font.toolLabel)
                .foregroundStyle(isSelected ? VM.Palette.textPrimary : VM.Palette.textSecondary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
        }
        .padding(.horizontal, VM.Space.xs)
        .padding(.vertical, VM.Space.s)
        .frame(maxWidth: .infinity)
        // 大きな文字の設定では、文字の分だけタイルが高くなる
        .frame(minHeight: 120)
        .background(isSelected ? VM.Palette.accentSoft : VM.Palette.surface,
                    in: RoundedRectangle(cornerRadius: VM.Radius.card, style: .continuous))
        .brandSelected(isSelected, cornerRadius: VM.Radius.card)
        .contentShape(Rectangle())
    }

    private static func ratioText(_ aspect: CanvasAspect) -> String {
        switch aspect {
        case .portrait9x16: return "9:16"
        case .landscape16x9: return "16:9"
        case .square: return "1:1"
        case .portrait4x5: return "4:5"
        case .landscape4x3: return "4:3"
        case .portrait3x4: return "3:4"
        case .original: return ""
        }
    }

    /// タイルの下に出す言葉(向きと主な使い道。比率の数字は上に出ている)
    private static func hintText(_ aspect: CanvasAspect) -> String {
        switch aspect {
        case .portrait9x16: return String(localized: "縦長・SNS向け")
        case .landscape16x9: return String(localized: "横長・YouTube向け")
        case .square: return String(localized: "正方形")
        case .portrait4x5, .portrait3x4: return String(localized: "縦長")
        case .landscape4x3: return String(localized: "横長")
        case .original: return ""
        }
    }

    private static func accessibilityName(_ aspect: CanvasAspect) -> String {
        switch aspect {
        case .portrait9x16: return String(localized: "縦 9:16")
        case .landscape16x9: return String(localized: "横 16:9")
        case .square: return String(localized: "正方形 1:1")
        case .portrait4x5: return String(localized: "縦 4:5")
        case .landscape4x3: return String(localized: "横 4:3")
        case .portrait3x4: return String(localized: "縦 3:4")
        case .original: return String(localized: "元のまま")
        }
    }
}

// MARK: - カード

private struct ProjectCardView: View {
    let meta: ProjectMeta
    let thumbnailRevision: Int
    let onOpen: () -> Void
    let onRename: () -> Void
    let onDuplicate: () -> Void
    let onExport: () -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: VM.Space.xs) {
            Button(action: onOpen) {
                // 16:9(たての動画は切らずに全体を出し、まわりをぼかして埋める)
                ProjectThumbnailView(projectID: meta.id, reloadKey: reloadKey)
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: VM.Radius.card, style: .continuous))
                    // 切った外側(はみ出した画像)ではタップを受けない。受けると、隣のカードのタップを横取りしていた
                    .contentShape(RoundedRectangle(cornerRadius: VM.Radius.card, style: .continuous))
                    .overlay(alignment: .bottomTrailing) {
                        durationBadge
                    }
                    // 「写真ライブラリから参照」のプロジェクトの印(写真アプリで元の動画を消すと使えなくなるため)
                    .overlay(alignment: .topLeading) {
                        if meta.effectiveMediaMode == .photoLibrary {
                            photoLibraryBadge
                        }
                    }
                    .overlay(
                        RoundedRectangle(cornerRadius: VM.Radius.card, style: .continuous)
                            .strokeBorder(VM.Palette.hairline, lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(meta.name) を開く")

            HStack(alignment: .center, spacing: VM.Space.xs) {
                VStack(alignment: .leading, spacing: VM.Space.xs) {
                    Text(meta.name)
                        .font(VM.Font.body.weight(.semibold))
                        .foregroundStyle(VM.Palette.textPrimary)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(VM.Font.caption)
                        .foregroundStyle(VM.Palette.textSecondary)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture(perform: onOpen)

                Menu {
                    menuItems
                } label: {
                    Image(systemName: "ellipsis")
                        .font(VM.Font.heading)
                        .foregroundStyle(VM.Palette.textPrimary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("その他の操作")
            }
            .padding(.leading, VM.Space.s)
            .padding(.bottom, VM.Space.s)
        }
        .vmCard(padding: 0)
        .contextMenu {
            menuItems
        }
    }

    private var reloadKey: String {
        "\(thumbnailRevision)-\(meta.updatedAt.timeIntervalSinceReferenceDate)"
    }

    private var subtitle: String {
        let date = ProjectDateText.relative(meta.updatedAt)
        return date + String(localized: " ・ \(meta.clipCount) クリップ")
    }

    private var photoLibraryBadge: some View {
        Label("写真を参照", systemImage: "photo.on.rectangle")
            .labelStyle(.titleAndIcon)
            .font(VM.Font.toolLabel)
            .foregroundStyle(VM.Palette.textPrimary)
            .padding(.horizontal, VM.Space.s)
            .padding(.vertical, VM.Space.xs)
            .background(VM.Palette.preview.opacity(0.72), in: Capsule())
            .vmOnVideo()
            .padding(VM.Space.s)
            .accessibilityLabel(Text("写真ライブラリから参照"))
    }

    private var durationBadge: some View {
        Text(ProjectDurationText.mss(meta.duration))
            .font(VM.Font.time.weight(.semibold))
            .foregroundStyle(VM.Palette.textPrimary)
            .padding(.horizontal, VM.Space.s)
            .padding(.vertical, VM.Space.xs)
            .background(VM.Palette.preview.opacity(0.72), in: Capsule())
            .vmOnVideo()
            .padding(VM.Space.s)
    }

    @ViewBuilder
    private var menuItems: some View {
        Button(action: onRename) {
            Label("名前を変更", systemImage: "pencil")
        }
        Button(action: onDuplicate) {
            Label("複製", systemImage: "plus.square.on.square")
        }
        Button(action: onExport) {
            Label("別の端末に送る", systemImage: "square.and.arrow.up")
        }
        Button(role: .destructive, action: onDelete) {
            Label("削除", systemImage: "trash")
        }
    }
}

// MARK: - サムネイル

private struct ProjectThumbnailView: View {
    let projectID: UUID
    /// 変わるとファイルを読み直す
    let reloadKey: String

    @State private var image: UIImage?

    var body: some View {
        VM.Palette.surfaceRaised
            .overlay {
                if let image {
                    if image.size.width < image.size.height * 1.3 {
                        // たて・正方形に近い動画: 全体を真ん中に出し、左右はぼかした同じ絵で埋める(16:9 に合わせると大きく切れるため)
                        ZStack {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFill()
                                .blur(radius: 18, opaque: true)
                                .opacity(0.55)
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFit()
                        }
                    } else {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                    }
                } else {
                    Image(systemName: "film")
                        .font(VM.Font.title)
                        .foregroundStyle(VM.Palette.textDisabled)
                }
            }
            .clipped()
            // はみ出した画像ではタップを受けない(枠の中だけ)
            .contentShape(Rectangle())
            .task(id: reloadKey) {
                image = ProjectStore.loadThumbnail(projectID: projectID)
            }
    }
}

// MARK: - 時間表示

private enum ProjectDurationText {
    /// m:ss
    static func mss(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0:00" }
        let total = Int(max(0, seconds).rounded(.down))
        return "\(total / 60):" + String(format: "%02d", total % 60)
    }
}

// MARK: - 日付表示

private enum ProjectDateText {
    /// 「今日 14:05」「昨日 9:30」「3日前」「2025/10/01」のような、わかりやすい日付
    static func relative(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDateInToday(date) {
            return String(localized: "今日 ") + time
        }
        if calendar.isDateInYesterday(date) {
            return String(localized: "昨日 ") + time
        }
        let startOfDate = calendar.startOfDay(for: date)
        let startOfNow = calendar.startOfDay(for: now)
        let days: Int = calendar.dateComponents([.day], from: startOfDate, to: startOfNow).day ?? 0
        if days >= 2 && days < 7 {
            return String(localized: "\(days)日前")
        }
        return date.formatted(date: .numeric, time: .omitted)
    }
}
