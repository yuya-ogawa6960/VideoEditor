import SwiftUI

// =====================================================================
// 「設定」(プロジェクト一覧の右上の歯車から開く)
//
// - アプリの見た目(標準・かっこいい・かわいい。AppSkinSection)
// - アカウントとポイント(AccountPointsView)
// - 文字起こしとAI仕上げ(TranscriptionSettingsView)、用語の登録、読み方の登録
// - プライバシーと広告(使い方の統計・広告の同意の見直し。AdPrivacySection)
// - サポート用の情報(ロック中の継続・バックグラウンド送信・広告の状態)。デバッグ・TestFlight のビルドだけ
// - 開発者モード(バージョンの行を 7 回タップで切り替え。既定はオフ)。実験中の機能(Osmo Pocket のライブビュー)
// プロジェクトを開かなくても、広告の同意や統計の送信を変えられるようにここに置く。
// =====================================================================

struct AppSettingsView: View {
    // 用語・読み方の登録の件数
    @State private var termCount: Int = 0
    @State private var readingCount: Int = 0
    /// 書き出した動画(Documents/Exports)の合計の大きさ(「書き出した動画の整理」の行に出す)
    @State private var exportsSizeText: String = ""

    // サポート用の情報(ロック中の継続・バックグラウンド送信・広告)
    @State private var diagnosticBundleID: String = ""
    @State private var diagnosticContinued: String = ""
    @State private var diagnosticUploads: String = ""
    @State private var diagnosticAds: String = ""
    @State private var showsDiagnostics: Bool = false
    /// バージョンの行を 5 回タップすると、サポート用の情報を出す(製品版では隠しておく)
    @State private var versionTaps: Int = 0
    @State private var revealsDiagnostics: Bool = false
    /// 開発者モード(AppSettings.developerMode)。バージョンの行を 7 回タップで切り替える
    @State private var settings = AppSettings.shared
    /// 開発者モードをオンにするときに出す、オーナー用の合言葉の入力(PlanStore.unlockOwnerPass)
    @State private var plans = PlanStore.shared
    @State private var asksOwnerCode = false
    @State private var ownerCode = ""
    @State private var ownerCodeResult: String?
    /// iPhone Duo で、編集画面のツールを右の列(時刻などが出る列)に縦に並べる(編集画面の「設定」からも切り替えられる)。
    /// 選んでいなければ、右の列がある画面では右に置く(ContentView.toolbarSideChosen)
    @AppStorage("editor.toolbarOnSide") private var toolbarOnSide = false

    private var toolbarOnSideBinding: Binding<Bool> {
        let current: Bool = ContentView.toolbarSideChosen ? toolbarOnSide : ContentView.trailingColumnAvailable()
        return Binding(get: { current }, set: { toolbarOnSide = $0 })
    }

    /// 「ツールを右の列に」のスイッチを出すか(編集画面で効く条件にそろえる)
    private var showsToolbarSideToggle: Bool {
        UIDevice.current.userInterfaceIdiom == .pad
            || ContentView.trailingColumnAvailable()
            || ContentView.toolbarSideChosen
    }

    /// 「書き出した動画を自動で消す」を選んだとき、すでに古い動画があれば、次に開いたときに消える本数を先に知らせる
    @State private var showsCleanupWarning = false
    @State private var cleanupCount: Int = 0

    private func applyAutoCleanup(_ days: Int) {
        settings.exportAutoCleanupDays = days
        guard days > 0 else { return }
        let count: Int = ExportFileStore.files(olderThanDays: days, in: ExportFileStore.listFiles()).count
        guard count > 0 else { return }
        cleanupCount = count
        // 選ぶメニューが閉じきってから出す
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { showsCleanupWarning = true }
    }

    init() {}

    var body: some View {
        VMForm {
            AppSkinSection()
            // ポイントのサーバーが無いビルド(準備中)では出さない
            if AccountService.shared.isAvailable {
                AccountPointsSection()
            }
            Section {
                NavigationLink {
                    TranscriptionSettingsView()
                } label: {
                    Text("文字起こしとAI仕上げ")
                }
                NavigationLink {
                    CaptionTermListView()
                } label: {
                    LabeledContent("用語の登録") {
                        Text(verbatim: "\(termCount)")
                            .monospacedDigit()
                    }
                }
                NavigationLink {
                    ReadingListView()
                } label: {
                    LabeledContent("読み方の登録") {
                        Text(verbatim: "\(readingCount)")
                            .monospacedDigit()
                    }
                }
            }
            // ふつうの iPhone では切り替えても何も変わらないので出さない(iPad・右の列がある画面・前に自分で切り替えた人には出す)
            if showsToolbarSideToggle {
                Section {
                    Toggle("iPhone Duo ではツールを右の列に", isOn: toolbarOnSideBinding)
                } footer: {
                    Text("横長に開いたとき、編集のツールを画面の右はしに縦に並べます")
                }
            }
            // 書き出した動画の整理(「ファイル」アプリに出る Documents/Exports)。開いて戻ったら合計を出し直す
            Section {
                NavigationLink {
                    ExportFilesView()
                        .onDisappear { exportsSizeText = ExportFileStore.totalSizeText() }
                } label: {
                    LabeledContent("書き出した動画の整理") {
                        Text(exportsSizeText)
                            .monospacedDigit()
                    }
                }
                Picker("書き出した動画を自動で消す", selection: Binding(
                    get: { settings.exportAutoCleanupDays },
                    set: { applyAutoCleanup($0) }
                )) {
                    ForEach(ExportAutoCleanup.allCases) { choice in
                        Text(choice.displayName).tag(choice.rawValue)
                    }
                }
                // 上の「アプリの見た目」を変えたとき、選んでいる値だけ前の色のまま残るので、作り直す
                .id(VM.skin)
            } footer: {
                Text("書き出してから選んだ日数がたった動画を、アプリを開いたときにこの iPhone の「ファイル」から消します。写真アプリに保存した動画は残ります。消した動画は元に戻せません。")
            }
            AdPrivacySection()
            Section {
                Button {
                    versionTaps += 1
                    if versionTaps >= 5 {
                        revealsDiagnostics = true
                        refreshDiagnostics()
                    }
                    // 同じ行を続けて 7 回で開発者モードを切り替える(5 回のサポート用の情報はそのまま)
                    // オンにするときは合言葉を聞く(空のまま・キャンセルでも開発者モードはオンになる)
                    if versionTaps == 7 {
                        if settings.developerMode {
                            settings.developerMode = false
                        } else {
                            settings.developerMode = true
                            if PlanStore.ownerPassAvailable, !plans.ownerPass {
                                ownerCode = ""
                                asksOwnerCode = true
                            }
                        }
                        versionTaps = 0
                    }
                } label: {
                    LabeledContent("バージョン") {
                        Text(verbatim: Self.versionText)
                            .foregroundStyle(VM.Palette.textSecondary)
                    }
                }
                .buttonStyle(.plain)
            }
            // 開発・テスト用の情報。審査員にも見えないよう、バージョンを 5 回タップしたときだけ出す
            if showsDiagnosticsSection {
                diagnosticsSection
            }
            // 実験中の機能。開発者モードのときだけ出す(既定はオフ)
            if settings.developerMode {
                developerSection
            }
        }
        .navigationTitle("設定")
        .navigationBarTitleDisplayMode(.inline)
        // 開発者向けなので文字は翻訳しない
        .alert(Text(verbatim: "合言葉"), isPresented: $asksOwnerCode) {
            SecureField(text: $ownerCode) { Text(verbatim: "合言葉") }
                .keyboardType(.numberPad)
            Button {
                if ownerCode.isEmpty { return }
                let message = plans.unlockOwnerPass(code: ownerCode)
                    ? "有料プランの機能を使えるようにしました"
                    : "合言葉が違います"
                // 入力のアラートが閉じきってから結果を出す
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { ownerCodeResult = message }
            } label: { Text(verbatim: "OK") }
            Button(role: .cancel) {} label: { Text(verbatim: "キャンセル") }
        }
        .alert(Text(verbatim: ownerCodeResult ?? ""), isPresented: Binding(
            get: { ownerCodeResult != nil },
            set: { if !$0 { ownerCodeResult = nil } }
        )) {
            Button(role: .cancel) {} label: { Text(verbatim: "OK") }
        }
        .alert("次にアプリを開くと、古い動画 \(cleanupCount) 本が消えます", isPresented: $showsCleanupWarning) {
            Button("OK") {}
            Button("やめる", role: .cancel) {
                settings.exportAutoCleanupDays = 0
            }
        } message: {
            Text("書き出してから選んだ日数がたっている動画です。写真アプリに保存した動画は残ります。消した動画は元に戻せません。")
        }
        .onAppear {
            termCount = CaptionTermDictionary.load().count
            readingCount = ReadingDictionary.load().count
            exportsSizeText = ExportFileStore.totalSizeText()
        }
    }

    // MARK: - サポート用の情報

    private static var versionText: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        return build.isEmpty ? short : "\(short) (\(build))"
    }

    private var showsDiagnosticsSection: Bool { revealsDiagnostics }

    private var diagnosticsSection: some View {
        Section {
            DisclosureGroup("サポート用の情報", isExpanded: $showsDiagnostics) {
                diagnosticRow(title: String(localized: "実行時のバンドル ID"), value: diagnosticBundleID, monospaced: true)
                // TestFlight で広告のポイントを受け取るには、この ID をサーバーの TEST_AD_USERS に入れる
                diagnosticRow(title: String(localized: "アカウント ID"), value: AccountService.shared.userID ?? "", monospaced: true)
                diagnosticRow(title: String(localized: "ロック中の継続"), value: diagnosticContinued, monospaced: false)
                diagnosticRow(title: String(localized: "バックグラウンド送信(クラウドAI)"), value: diagnosticUploads, monospaced: false)
                diagnosticRow(title: String(localized: "広告の状態"), value: diagnosticAds, monospaced: true)
                Button {
                    refreshDiagnostics()
                } label: {
                    Label("情報を更新", systemImage: "arrow.clockwise")
                }
            }
        }
    }

    // MARK: - 開発者モード

    /// 開発者向けの画面なので文字は翻訳しない(Text(verbatim:))
    private var developerSection: some View {
        Section {
            #if OSMO_LIVE
            NavigationLink {
                OsmoLiveMonitorView()
            } label: {
                Text(verbatim: "Osmo Pocket ライブビュー(実験)")
            }
            #else
            Text(verbatim: "このビルドには Osmo Pocket の実験は入っていません(リポジトリ変数 OSMO_LIVE)")
                .font(.footnote)
                .foregroundStyle(VM.Palette.textSecondary)
            #endif
            if !PlanStore.ownerPassAvailable {
                // App Store 版では合言葉を使えない
                EmptyView()
            } else if plans.ownerPass {
                Text(verbatim: "有料プランの機能を無料で使えます(4K・長さ無制限。広告は出ます。クラウド AI はポイントを使います)")
                    .font(.footnote)
                    .foregroundStyle(VM.Palette.textSecondary)
                Button {
                    plans.disableOwnerPass()
                } label: {
                    Text(verbatim: "有料プランの機能を戻す")
                }
            } else {
                Button {
                    ownerCode = ""
                    asksOwnerCode = true
                } label: {
                    Text(verbatim: "合言葉を入れる")
                }
            }
            Button {
                settings.developerMode = false
            } label: {
                Text(verbatim: "開発者モードをオフにする")
            }
        } header: {
            Text(verbatim: "開発者モード")
        }
    }

    private func diagnosticRow(title: String, value: String, monospaced: Bool) -> some View {
        let valueFont: Font = monospaced ? Font.system(.footnote, design: .monospaced) : Font.footnote
        let valueText: String = value.isEmpty ? "—" : value
        return VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.subheadline)
            Text(valueText)
                .font(valueFont)
                .foregroundStyle(VM.Palette.textSecondary)
                .textSelection(.enabled)
        }
        .padding(.vertical, 2)
    }

    private func refreshDiagnostics() {
        diagnosticBundleID = ContinuedProcessing.runtimeBundleIdentifier
        diagnosticContinued = ContinuedProcessing.lastDiagnostic
        diagnosticUploads = CloudBackgroundUploader.shared.diagnosticSummary()
        diagnosticAds = AdsManager.shared.diagnosticSummary()
    }
}
