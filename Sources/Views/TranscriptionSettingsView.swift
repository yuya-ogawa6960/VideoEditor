import SwiftUI
import UIKit

// =====================================================================
// 「文字起こしとAI仕上げ」の設定画面
//
// - エンジン(Apple / Whisper / クラウドAI)の選択と説明
// - Whisper モデルの選択・ダウンロード(進捗)・削除
// - OpenAI API キー(Keychain 保存、保存後は末尾 4 文字のみ表示。いつも「自分の OpenAI キー」に折りたたむ)
// - AI 仕上げの ON/OFF とエンジン
// プライバシー・サポート用の情報は「設定」(AppSettingsView)にある。
//
// 使い方: NavigationStack の中に `TranscriptionSettingsView()` を置く(push)。
// シートで出すときは `TranscriptionSettingsSheet()`(NavigationStack + 完了ボタン付き)。
// =====================================================================

// 入力形式だけを端末上で確認する。実際の認証や課金方法の切り替えは行わない。
enum UX1TranscriptionKey {
    static func normalized(_ value: String) -> String? {
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.hasPrefix("sk-"), key.count > 3,
              key.unicodeScalars.allSatisfy({ $0.value > 32 && $0.value < 127 }) else { return nil }
        return key
    }

    static func savedMessage(usesPoints: Bool) -> String {
        if usesPoints {
            return String(localized: "今は「ポイントで使う」設定です。自分のキーを使うには「アカウントとポイント」→「クラウド AI の使い方」で切り替えてください。キーの有効性は未確認です。")
        }
        return String(localized: "この端末にキーを保存しました。キーの有効性は未確認です。")
    }
}

struct TranscriptionSettingsView: View {
    @State private var settings = AppSettings.shared
    @State private var account = AccountService.shared

    // API キー入力
    @State private var keyDraft: String = ""
    @State private var isEditingKey: Bool = false
    /// 「自分の OpenAI キー」を開いているか
    @State private var showsOwnKey: Bool = false
    @State private var showsKeyDeleteConfirmation: Bool = false

    // Whisper モデル
    @State private var downloadProgress: Double? = nil
    @State private var downloadStatus: String = ""
    @State private var downloadTask: Task<Void, Never>? = nil
    @State private var downloadedModels: Set<String> = []
    @State private var downloadedSize: Int64 = 0
    @State private var showsDeleteConfirmation: Bool = false
    /// 「モデルをダウンロード」の前のサイズの確認
    @State private var showsDownloadConfirmation: Bool = false

    // 通知
    @State private var alertTitle: String = ""
    @State private var alertMessage: String? = nil

    // 前回の文字起こし結果
    @State private var cachedTranscriptCount: Int = 0
    @State private var showsCacheDeleteConfirmation = false
    @State private var cacheDeleteNotice: String?
    // 用語の登録
    @State private var termCount: Int = 0
    /// 設定アプリから戻ったときに Apple Intelligence が使えるかを見直すきっかけ
    @State private var availabilityCheck = 0
    @Environment(\.scenePhase) private var scenePhase

    init() {}

    var body: some View {
        Form {
            engineSection
            if settings.transcriptionEngine == .whisper {
                whisperSection
            }
            // ポイントのサーバーが無いビルド(準備中)では出さない(「設定」・一覧と同じ)
            if account.isAvailable {
                AccountPointsSection()
                    .vmTranscriptionRows()
            }
            cloudSection
            polishSection
            termSection
            transcriptCacheSection
        }
        .scrollContentBackground(.hidden)
        .vmScreenBackground()
        .navigationTitle("文字起こしとAI仕上げ")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(VM.Palette.background, for: .navigationBar)
        // 設定アプリで Apple Intelligence をオンにして戻ってきたら、表示を見直す
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { availabilityCheck += 1 }
        }
        .onAppear {
            // Whisper が入っていないビルドでは選べないので、前に選んでいたら Apple に戻す
            if settings.transcriptionEngine == .whisper, !WhisperTranscriber.isAvailable {
                settings.transcriptionEngine = .apple
            }
            // ポイントのサーバーが無いビルドでクラウドを選んでいて、キーがまだ無いときはキーの欄を開いておく
            if !account.isAvailable, settings.transcriptionEngine == .cloud, !settings.hasOpenAIKey {
                showsOwnKey = true
            }
            refreshModelState()
            cachedTranscriptCount = TranscriptCache.shared.storedCount
            termCount = CaptionTermDictionary.load().count
        }
        .alert(alertTitle, isPresented: alertBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(alertMessage ?? "")
        }
        .confirmationDialog("ダウンロード済みの Whisper モデルをすべて削除しますか?",
                            isPresented: $showsDeleteConfirmation, titleVisibility: .visible) {
            Button("削除", role: .destructive) { deleteModels() }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("次に Whisper で文字起こしするときに再ダウンロードされます。")
        }
        .confirmationDialog("OpenAI の API キーを削除しますか?",
                            isPresented: $showsKeyDeleteConfirmation, titleVisibility: .visible) {
            Button("削除", role: .destructive) { deleteKey() }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("もう一度使うときは入力し直してください。")
        }
        // Whisper モデルはサイズを見せてからダウンロードする
        .confirmationDialog(whisperDownloadTitle,
                            isPresented: $showsDownloadConfirmation, titleVisibility: .visible) {
            Button("ダウンロード") { startDownload() }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("Wi-Fi 推奨。")
        }
        // クラウドAI(OpenAI)に変えたときは、初回だけ送り先の確認(CloudAIGateway.ensureConsent)。断ったら元に戻す
        .onChange(of: settings.transcriptionEngine) { previous, engine in
            guard engine == .cloud else { return }
            Task { @MainActor in
                let agreed = await CloudAIGateway.ensureConsent()
                if !agreed, settings.transcriptionEngine == .cloud {
                    settings.transcriptionEngine = previous
                }
            }
        }
        // 「仕上げに使うAI」をクラウドにしたときも、字幕の文を OpenAI に送る前の確認を出す。断ったら元に戻す
        .onChange(of: settings.polishEngine) { previous, engine in
            guard engine == .cloud else { return }
            Task { @MainActor in
                let agreed = await CloudAIGateway.ensureConsent()
                if !agreed, settings.polishEngine == .cloud {
                    settings.polishEngine = previous
                }
            }
        }
        // 前のバージョンでクラウドを選んだまま同意していない人にも、この画面を開いたときに確かめる
        // (同意するまで、自動の仕上げはクラウドに送らない。SubtitlePolisher.resolveEngine)
        .task {
            guard settings.polishEngine == .cloud,
                  !UserDefaults.standard.bool(forKey: CloudAIGateway.consentKey) else { return }
            let agreed = await CloudAIGateway.ensureConsent()
            if !agreed, settings.polishEngine == .cloud {
                settings.polishEngine = .auto
            }
        }
    }

    /// 「モデルをダウンロード」の確認の題(「base(約150MB)をダウンロードします」)
    private var whisperDownloadTitle: String {
        guard let option = WhisperModelOption.option(for: settings.whisperModel) else {
            return String(localized: "Whisper のモデルをダウンロードします")
        }
        return String(localized: "\(option.displayName)(\(option.sizeHint))をダウンロードします")
    }

    private var alertBinding: Binding<Bool> {
        Binding(get: { alertMessage != nil },
                set: { if !$0 { alertMessage = nil } })
    }

    /// クラウド AI をポイントで使っている(isSignedIn も読んで、サインイン・サインアウトで描き直す)
    private var usesPoints: Bool {
        account.isSignedIn && account.usesPoints
    }

    // MARK: - 用語の登録

    private var termSection: some View {
        Section {
            NavigationLink {
                CaptionTermListView()
            } label: {
                LabeledContent("用語の登録") {
                    Text(verbatim: "\(termCount)")
                        .monospacedDigit()
                }
            }
        }
        .vmTranscriptionRows()
    }

    // MARK: - 前回の文字起こし結果

    private var transcriptCacheSection: some View {
        Section {
            Button(role: .destructive) {
                showsCacheDeleteConfirmation = true
            } label: {
                HStack {
                    Text("前回の文字起こし結果を消す")
                    Spacer()
                    Text(verbatim: "\(cachedTranscriptCount)")
                        .foregroundStyle(VM.Palette.textSecondary)
                        .monospacedDigit()
                }
            }
            .disabled(cachedTranscriptCount == 0)
            .confirmationDialog("前回の文字起こし結果を消しますか？",
                                isPresented: $showsCacheDeleteConfirmation, titleVisibility: .visible) {
                Button("消す", role: .destructive) {
                    TranscriptCache.shared.removeAll()
                    cachedTranscriptCount = TranscriptCache.shared.storedCount
                    cacheDeleteNotice = cachedTranscriptCount == 0
                        ? String(localized: "前回の文字起こし結果を消しました。")
                        : String(localized: "消せなかった結果があります。もう一度お試しください。")
                }
                Button("キャンセル", role: .cancel) {}
            } message: {
                Text("次に同じ動画を文字起こしすると、最初からやり直します。クラウドAIでは再び音声を送信し、ポイントがもう一度かかります。自分のキーを使う場合は OpenAI から再び料金が請求されます。")
            }
            if let cacheDeleteNotice {
                Text(cacheDeleteNotice)
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.textSecondary)
            }
        } footer: {
            Text("同じクリップは前回の結果を使い、音声を送り直しません。")
        }
        .vmTranscriptionRows()
    }

    // MARK: - エンジン

    private var engineSection: some View {
        Section {
            Picker("方式", selection: $settings.transcriptionEngine) {
                ForEach(availableEngines) { engine in
                    Text(engine.displayName).tag(engine)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()

            EngineDescriptionView(engine: settings.transcriptionEngine)
                .padding(.vertical, VM.Space.xs)

            if settings.transcriptionEngine == .cloud, !settings.isCloudConfigured {
                Label(cloudNotConfiguredHint, systemImage: "key")
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.warning)
            }
        } header: {
            Text("文字起こしの方式")
        } footer: {
            Text("迷ったら Apple で十分です。")
        }
        .vmTranscriptionRows()
    }

    /// 選べる方式(Whisper が入っていないビルドでは出さない)
    private var availableEngines: [TranscriptionEngine] {
        TranscriptionEngine.allCases.filter { $0 != .whisper || WhisperTranscriber.isAvailable }
    }

    /// クラウドAI を選んだのに使えないときの案内(サインイン・ポイントの設定・キーのどれで使えるようになるか)
    private var cloudNotConfiguredHint: String {
        if !account.isAvailable {
            return String(localized: "下の「自分の OpenAI キー」を入れると使えます。")
        }
        if account.isSignedIn {
            return String(localized: "「アカウントとポイント」でポイントを使うか、下の「自分の OpenAI キー」を入れてください。")
        }
        return String(localized: "サインインするか、下の「自分の OpenAI キー」を入れてください。")
    }

    // MARK: - Whisper

    private var whisperSection: some View {
        Section {
            Picker("モデル", selection: $settings.whisperModel) {
                ForEach(WhisperModelOption.all) { option in
                    Text("\(option.displayName) ・ \(option.sizeHint)").tag(option.id)
                }
            }

            WhisperModelDetailView(option: WhisperModelOption.option(for: settings.whisperModel),
                                   isDownloaded: downloadedModels.contains(settings.whisperModel))

            // base は日本語の聞き間違いが多い(どのモデルも端末の中で動くので、ポイントは使わない)
            if AppSettings.isLowMemoryDevice {
                // メモリの少ない端末: large は重すぎることがあるので、選んでいるときは注意を出す(base から large へもすすめない)
                if settings.whisperModel == AppSettings.largeWhisperModel {
                    Label("この端末はメモリが少ないため、large-v3 turbo は途中で止まったりアプリが落ちたりすることがあります。small をおすすめします。",
                          systemImage: "exclamationmark.triangle")
                        .font(VM.Font.caption)
                        .foregroundStyle(VM.Palette.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if settings.whisperModel == WhisperModelOption.lightestID {
                Text("日本語の動画では聞き間違いが多くなります。日本語には large-v3 turbo をおすすめします。どのモデルも端末の中で動くので、ポイントは使いません。")
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let progress = downloadProgress {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: min(max(progress, 0), 1))
                        .tint(VM.Palette.robot)
                    Text(downloadStatus.isEmpty ? String(localized: "ダウンロード中…") : downloadStatus)
                        .font(VM.Font.caption)
                        .foregroundStyle(VM.Palette.textSecondary)
                }
                Button("キャンセル", role: .destructive) { cancelDownload() }
            } else {
                Button {
                    showsDownloadConfirmation = true
                } label: {
                    Label(downloadedModels.contains(settings.whisperModel) ? String(localized: "ダウンロード済み") : String(localized: "モデルをダウンロード"),
                          systemImage: downloadedModels.contains(settings.whisperModel) ? "checkmark.circle" : "arrow.down.circle")
                }
                .disabled(!WhisperTranscriber.isAvailable || downloadedModels.contains(settings.whisperModel))
            }

            if downloadedSize > 0 {
                HStack {
                    Text("保存領域")
                    Spacer()
                    Text(ByteCountFormatter.string(fromByteCount: downloadedSize, countStyle: .file))
                        .foregroundStyle(VM.Palette.textSecondary)
                }
                Button("ダウンロード済みモデルを削除", role: .destructive) {
                    showsDeleteConfirmation = true
                }
                .disabled(downloadProgress != nil)
            }
        } header: {
            Text("Whisper モデル")
        } footer: {
            Text("初回は文字起こしの開始時に自動でダウンロードします。Wi-Fi 推奨。")
        }
        .vmTranscriptionRows()
    }

    // MARK: - クラウドAI

    private var cloudSection: some View {
        Section {
            if settings.transcriptionEngine == .cloud {
                Picker("クラウドの精度", selection: $settings.cloudQuality) {
                    ForEach(CloudTranscriptionQuality.allCases) { quality in
                        Text(quality.displayName).tag(quality)
                    }
                }
                Text(settings.cloudQuality.detail)
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.textSecondary)
            }

            // 自分のキーはいつも折りたたむ(サインインしてポイントで使う人には要らないため。サインインは上の「アカウントとポイント」)
            DisclosureGroup("自分の OpenAI キー", isExpanded: $showsOwnKey) {
                ownKeyRows
            }
        } header: {
            Text("クラウドAI")
        } footer: {
            if usesPoints {
                Text("音声はサーバーを通して OpenAI か Cloudflare に、字幕は OpenAI に送られます。")
            } else {
                Text("音声と字幕は OpenAI に送られ、自分のキーでは OpenAI から請求されます。")
            }
        }
        .vmTranscriptionRows()
    }

    /// 自分の OpenAI キー(入力・変更・削除・取得のリンク)
    @ViewBuilder
    private var ownKeyRows: some View {
        if usesPoints {
            Text("今はポイントで使っています。キーを保存しても自動では切り替わりません。")
                .font(VM.Font.caption)
                .foregroundStyle(VM.Palette.warning)
        }
        if settings.hasOpenAIKey, !isEditingKey {
            HStack {
                Text("API キー")
                Spacer()
                if UX1TranscriptionKey.normalized(settings.openAIKey) != nil {
                    Text(settings.openAIKeyHint)
                        .font(VM.Font.body.monospaced())
                        .foregroundStyle(VM.Palette.textSecondary)
                } else {
                    Text("キーの形式を確認してください").foregroundStyle(VM.Palette.warning)
                }
            }
            Button("キーを変更") {
                keyDraft = ""
                isEditingKey = true
            }
            Button("キーを削除", role: .destructive) {
                showsKeyDeleteConfirmation = true
            }
        } else {
            HStack {
                SecureField("sk-… を入力", text: $keyDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("貼り付け") {
                    let pasted = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    guard !pasted.isEmpty else {
                        showAlert(title: String(localized: "貼り付けできません"),
                                  message: String(localized: "コピーしたキーがありません。"))
                        return
                    }
                    keyDraft = pasted
                }
                .buttonStyle(.borderless)
            }
            HStack {
                Button("保存") { saveKey() }
                    .buttonStyle(.borderless)
                    .disabled(keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if settings.hasOpenAIKey {
                    Spacer()
                    Button("キャンセル") {
                        keyDraft = ""
                        isEditingKey = false
                    }
                    .buttonStyle(.borderless)
                }
            }
        }

        if let url = URL(string: "https://platform.openai.com/api-keys") {
            Link(destination: url) {
                Label("OpenAI でキーを作る", systemImage: "safari")
            }
        }
    }

    // MARK: - AI 仕上げ

    private var polishSection: some View {
        Section {
            Toggle("AI で字幕を仕上げる", isOn: $settings.polishSubtitles)
                .tint(VM.Palette.accent)

            Picker("仕上げに使うAI", selection: $settings.polishEngine) {
                ForEach(PolishEngine.allCases) { engine in
                    Text(engine.displayName).tag(engine)
                }
            }
            .disabled(!settings.polishSubtitles)

            // お金・ポイントがかかるクラウドだけ説明を残す
            if settings.polishEngine == .cloud {
                Text(settings.polishEngine.detail)
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.textSecondary)
            }

            // 選んだものと実際に使うものが違うときだけ出す(Apple Intelligence が使えないときは、その理由)
            if let note = polishResolvedNote {
                Text(note)
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .id(availabilityCheck)
            }
        } header: {
            Text("AI 仕上げ")
        } footer: {
            Text("句読点・言いよどみ・長い字幕の分割を AI が直します。")
        }
        .vmTranscriptionRows()
    }

    /// 「仕上げに使うAI」と実際に使われる AI が違うときの 1 行(自動のときは何が使われるか)。同じなら nil
    private var polishResolvedNote: String? {
        guard settings.polishSubtitles else { return nil }
        let resolved = SubtitlePolisher.resolveEngine(settings: settings)
        let expected: SubtitlePolisher.ResolvedEngine?
        switch settings.polishEngine {
        case .auto: expected = nil
        case .onDevice: expected = .onDevice
        case .cloud: expected = .cloud
        case .none: expected = SubtitlePolisher.ResolvedEngine.none
        }
        _ = availabilityCheck
        if let expected, expected == resolved { return nil }
        if resolved == .none {
            // 端末内(自動も)を使うつもりで使えないときは、使えない理由を出す
            if settings.polishEngine == .onDevice || settings.polishEngine == .auto,
               let reason = SubtitlePolisher.onDeviceUnavailableReason {
                return reason
            }
            return String(localized: "この端末では今は使われません")
        }
        let name = SubtitlePolisher.displayName(of: resolved)
        return String(localized: "\(name) を使います")
    }

    // MARK: - 操作

    private func refreshModelState() {
        let transcriber = WhisperTranscriber.shared
        downloadedModels = Set(transcriber.downloadedModels())
        downloadedSize = transcriber.downloadedSizeBytes()
    }

    private func startDownload() {
        guard downloadTask == nil, WhisperTranscriber.isAvailable else { return }
        let model = settings.whisperModel
        downloadProgress = 0
        downloadStatus = String(localized: "準備中…")
        downloadTask = Task {
            do {
                try await WhisperTranscriber.shared.download(model: model) { fraction, status in
                    Task { @MainActor in
                        downloadProgress = fraction
                        downloadStatus = status
                    }
                }
                await MainActor.run {
                    finishDownload()
                }
            } catch is CancellationError {
                await MainActor.run {
                    finishDownload()
                }
            } catch {
                let message = error.localizedDescription
                await MainActor.run {
                    finishDownload()
                    showAlert(title: String(localized: "ダウンロードに失敗しました"), message: message)
                }
            }
        }
    }

    private func finishDownload() {
        downloadProgress = nil
        downloadStatus = ""
        downloadTask = nil
        refreshModelState()
    }

    private func cancelDownload() {
        downloadTask?.cancel()
        downloadStatus = String(localized: "キャンセル中…")
    }

    private func deleteModels() {
        WhisperTranscriber.shared.deleteDownloadedModels()
        refreshModelState()
    }

    /// 「キーを削除」の確認のあと
    private func deleteKey() {
        settings.openAIKey = ""
        keyDraft = ""
        isEditingKey = false
    }

    private func saveKey() {
        guard let key = UX1TranscriptionKey.normalized(keyDraft) else {
            showAlert(title: String(localized: "キーを確認してください"),
                      message: String(localized: "「sk-」で始まる OpenAI の API キーをコピーし直して、もう一度貼り付けてください。"))
            return
        }
        settings.openAIKey = key
        keyDraft = ""
        isEditingKey = false
        showAlert(title: String(localized: "保存しました"),
                  message: UX1TranscriptionKey.savedMessage(usesPoints: usesPoints))
    }

    private func showAlert(title: String, message: String) {
        alertTitle = title
        alertMessage = message
    }
}

// MARK: - 部品

private extension View {
    func vmTranscriptionRows() -> some View {
        listRowBackground(VM.Palette.surface)
            .listRowSeparatorTint(VM.Palette.hairline)
    }
}

private struct EngineDescriptionView: View {
    let engine: TranscriptionEngine

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(engine.pros, id: \.self) { item in
                Label(item, systemImage: "checkmark.circle")
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.success)
            }
            ForEach(engine.cons, id: \.self) { item in
                Label(item, systemImage: "exclamationmark.triangle")
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.warning)
            }
        }
    }
}

private struct WhisperModelDetailView: View {
    let option: WhisperModelOption?
    let isDownloaded: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: VM.Space.xs) {
            if let option {
                Text("\(option.displayName) ・ \(option.sizeHint)")
                    .font(VM.Font.caption.weight(.semibold))
                    .foregroundStyle(VM.Palette.textPrimary)
                Text(option.detail)
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.textSecondary)
            }
            Label(isDownloaded ? String(localized: "ダウンロード済み") : String(localized: "未ダウンロード"),
                  systemImage: isDownloaded ? "checkmark.circle.fill" : "icloud.and.arrow.down")
                .font(VM.Font.caption)
                .foregroundStyle(isDownloaded ? VM.Palette.success : VM.Palette.textSecondary)
        }
    }
}

/// シート表示用(NavigationStack と「完了」ボタン付き)
struct TranscriptionSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss

    init() {}

    var body: some View {
        NavigationStack {
            TranscriptionSettingsView()
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完了") { dismiss() }
                    }
                }
        }
    }
}
