import Foundation
import NaturalLanguage
#if canImport(FoundationModels)
import FoundationModels
#endif

// =====================================================================
// 字幕の AI 仕上げ(LLM による校正)
//
// 音声認識 → SubtitleSegmenter の後に呼ぶ。句読点の補正・残ったフィラーの除去・
// 誤認識の修正を行い、長すぎる字幕は文の切れ目で 2 つに分ける(時刻は文字数比で配分)。
//
// エンジン:
//   (a) 端末内: FoundationModels(iOS 26+、Apple Intelligence が有効な端末)
//   (b) クラウド: OpenAI Chat Completions(gpt-4o-mini。ポイントのサーバー経由か、ユーザーの API キー)
//   (c) なし
//   文字起こしの後の自動の仕上げ(polish)は resolveEngine で決める(クラウドは「クラウド」を選んだときだけ。利用料を黙ってかけない)。
//   利用者が押して始める AI 翻訳(translate の userInitiated)は resolveExplicitEngine で決める
//   (「使わない」でも Apple Intelligence か、ポイント / API キーのクラウドを使う)。
//
// 字幕はバッチ(クラウド 80 件 / 端末内 16 件)に分けて送る。クラウドは最大 3 バッチを同時に送り、
// 端末内モデルは 1 本ずつ。結果はバッチ順にまとめる。
// 応答が途中で切れていたら、終わりまで書けている行だけを使い、残りをもう一度頼む。ただしクラウドで頼み直すのは、
// サーバーが読めない応答の分のポイントを戻したとき(x-vm-refunded)か、自分の API キーのときだけ(目安より多くは使わない)。
// 応答が無かった = エラーのときは頼み直さない。端末内はコンテキストが小さいので、1 件も読めなければ半分に割り、3 段まで。
// 失敗しても例外は投げず、入力をそのまま返す(バッチ単位で部分的に適用される)。直近の失敗は lastError に残す。
// id・時刻・単語タイミングはできる限り保持し、本文が変わった cue の単語は新しい本文に合わせて再配分する。
//
// クラウドの一時的な通信エラー(タイムアウト・回線切れ・NSPOSIXErrorDomain の接続中断など)はバッチごとに送り直す:
// 送信中にバックグラウンド(画面ロックなど)へ入っていたなら(戻ってから失敗が届いた場合も含む)
// フォアグラウンドに戻るまで待ってから(回数に数えない)、
// フォアグラウンドなら 2・4・8・16 秒おいて合計 6 回まで。使い切ったら同じ実行の残りのリクエストはすぐに諦める。
// =====================================================================

/// AI 仕上げ・翻訳の失敗の種類(SubtitlePolisher.lastError)。
/// 画面が「サインイン」「ポイントを増やす」「API キーを確認」のどれを案内するかは CloudAIGateway.recovery(for:) で決める
enum SubtitlePolisherError: LocalizedError {
    /// 使える AI が無い(Apple Intelligence が使えず、サインインも API キーも無い)
    case noEngine
    /// クラウドを使う判定なのに認証が無い(送る直前にサインアウトされたときなど)
    case notConfigured
    /// ポイント(サーバー)のログインの期限が切れた(サインアウト済み)
    case sessionExpired
    /// ポイント不足(402)
    case insufficientPoints
    /// 自分の OpenAI キーが正しくない(自分のキーで送ったときだけ)
    case invalidAPIKey
    /// そのほか(通信・サーバー・端末内 AI のエラー、応答を読めなかった、など。文をそのまま見せる)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .noEngine: return CloudAIGateway.noEngineMessage
        case .notConfigured: return CloudAIGateway.notConfiguredMessage
        case .sessionExpired: return CloudAIGateway.sessionExpiredMessage
        case .insufficientPoints: return CloudAIGateway.insufficientPointsMessage
        case .invalidAPIKey: return CloudAIGateway.invalidAPIKeyMessage
        case .failed(let message): return message
        }
    }
}

enum SubtitlePolisher {

    enum ResolvedEngine: Equatable {
        case onDevice
        case cloud
        case none
    }

    static let cloudModel = "gpt-4o-mini"
    static var cloudEndpoint: URL { CloudAIGateway.chatURL }

    /// 1 回のリクエストに入れる字幕数
    static let cloudBatchSize = 80
    /// 端末内モデルはコンテキストが小さいので少なめ
    static let onDeviceBatchSize = 16
    /// クラウドで同時に送るバッチ数の上限(端末内モデルは 1 本ずつ)
    static let cloudMaxConcurrentBatches = 3

    private static func batchSize(for engine: ResolvedEngine) -> Int {
        engine == .onDevice ? onDeviceBatchSize : cloudBatchSize
    }

    private static func maxConcurrentBatches(for engine: ResolvedEngine) -> Int {
        engine == .cloud ? cloudMaxConcurrentBatches : 1
    }

    /// 読めなかった分を頼み直す回数の上限。クラウドは 2 回まで(頼み直してよいのは Reply.mayAskAgain のときだけ)。
    /// 端末内モデルは無料だがコンテキストが小さいので 3 段まで(16 → 8 → 4 件)
    private static func maxSplitDepth(for engine: ResolvedEngine) -> Int {
        engine == .onDevice ? 3 : 2
    }

    /// AI の返事
    struct Reply: Sendable {
        var text: String
        /// 読めなかった分をもう一度頼んでも、利用料が目安を超えない
        /// (サーバーがその分のポイントを戻した・端末の中の AI・自分の API キーで返事が途中で切れた)
        var mayAskAgain: Bool
    }

    /// クラウド(ポイント)で lineCount 件を校正・翻訳したときの目安のポイント。
    /// cloudBatchSize 件ごとに 1 リクエスト、1 リクエストはサーバーの "chat" の値段(読めなかった応答の分はサーバーが戻す)
    static func estimatedPoints(lineCount: Int) -> Int {
        guard lineCount > 0 else { return 0 }
        let requests = (lineCount + cloudBatchSize - 1) / cloudBatchSize
        return requests * AccountService.shared.price("chat", default: 20)
    }

    // MARK: - 直近のエラー(表示・デバッグ用。キーは含めない)

    private static let errorLock = NSLock()
    private static var storedLastError: SubtitlePolisherError?

    /// 直近の失敗(polish / translate / summarize を始めるたびに消す)。成功したとき・まだ何もしていないときは nil。
    /// 画面は CloudAIGateway.recovery(for:) に渡して、サインイン / ポイント / API キーのどれを案内するか決める
    static var lastError: SubtitlePolisherError? {
        errorLock.lock()
        defer { errorLock.unlock() }
        return storedLastError
    }

    /// lastError の文
    static var lastErrorMessage: String? { lastError?.errorDescription }

    private static func setLastError(_ error: SubtitlePolisherError?) {
        errorLock.lock()
        storedLastError = error
        errorLock.unlock()
    }

    /// 応答は届いたのに 1 件も読めなかったとき(ほかの失敗が記録されていなければ、その旨を残す)
    private static func setUnreadableReplyErrorIfNeeded() {
        errorLock.lock()
        defer { errorLock.unlock() }
        if storedLastError == nil {
            storedLastError = .failed(String(localized: "AI の応答を読み取れませんでした。もう一度お試しください"))
        }
    }

    // MARK: - クラウド通信の状態(1 回の polish / translate / summarize で共有)

    private final class CloudRequestState: @unchecked Sendable {
        /// バックグラウンド待ちの通知先(文字起こしの状態表示用。無ければ nil)
        let pauseReporter: BackgroundPauseReporter?
        private let lock = NSLock()
        private var gaveUp = false

        let pointStop: PointStop

        init(pauseReporter: BackgroundPauseReporter?, usage: GrowthRules.Usage = .polish) {
            pointStop = PointStop(usage)
            self.pauseReporter = pauseReporter
        }

        /// どれかのリクエストが一時的な通信エラーの再試行を使い切ったか
        /// (それ以降のバッチや、半分に割った再試行はすぐに諦める)
        var hasGivenUp: Bool {
            lock.lock()
            defer { lock.unlock() }
            return gaveUp
        }

        func giveUp() {
            lock.lock()
            gaveUp = true
            lock.unlock()
        }
    }

    // MARK: - エンジンの解決

    /// 端末内モデル(Apple Intelligence)が今すぐ使えるか
    static var isOnDeviceAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            if case .available = SystemLanguageModel.default.availability {
                return true
            }
            return false
        }
        #endif
        return false
    }

    /// 端末内モデル(Apple Intelligence)が使えない理由(使えるときは nil)。
    /// 前は「この端末では今は使われません」としか出さず、対応している端末(iPhone Duo など)でも、
    /// オフになっているのか、準備中なのかがわからなかった
    static var onDeviceUnavailableReason: String? {
        switch AppleIntelligenceCheck.state {
        case .available:
            return nil
        case .deviceNotEligible:
            return String(localized: "この端末は Apple Intelligence に対応していません")
        case .notEnabled:
            return String(localized: "Apple Intelligence がオンになっていません。設定アプリの上の検索で「Apple Intelligence」と入れて、オンにしてください。iPhone の言語と Siri の言語が違うときも使えません")
        case .modelNotReady:
            return String(localized: "Apple Intelligence を準備中です。Wi-Fi と電源につないでしばらく待つと使えるようになります")
        case .unavailable:
            if #available(iOS 26.0, *) {
                return String(localized: "Apple Intelligence が今は使えません")
            }
            return String(localized: "Apple Intelligence は iOS 26 以降で使えます")
        }
    }

    /// 文字起こしの後の自動の仕上げのエンジン
    static func resolveEngine(settings: AppSettings) -> ResolvedEngine {
        switch settings.polishEngine {
        case .none:
            return .none
        case .onDevice:
            return isOnDeviceAvailable ? .onDevice : .none
        case .cloud:
            // 送る前の同意(CloudAIGateway.ensureConsent)がまだなら送らない(「仕上げに使うAI」の画面で同意を聞く)
            return settings.isCloudConfigured && UserDefaults.standard.bool(forKey: CloudAIGateway.consentKey) ? .cloud : .none
        case .auto:
            // 自動ではクラウドに頼らない(利用料をかけるのは「クラウド」を選んだときだけ)
            return isOnDeviceAvailable ? .onDevice : .none
        }
    }

    /// 利用者が押して始める機能(AI 翻訳・台本・構成案)のエンジン。
    /// 「仕上げに使うAI」は自動の仕上げの設定なので、「使わない」「自動」「端末内」でも Apple Intelligence があればそれを使い、
    /// 無ければサインイン済み(ポイント)か API キーがあるときクラウドを使う。「クラウド」は認証がある限りクラウドを優先する
    static func resolveExplicitEngine(settings: AppSettings) -> ResolvedEngine {
        let cloud = settings.isCloudConfigured
        if settings.polishEngine == .cloud, cloud { return .cloud }
        if isOnDeviceAvailable { return .onDevice }
        return cloud ? .cloud : .none
    }

    /// 進捗表示用の名前
    static func displayName(of engine: ResolvedEngine) -> String {
        switch engine {
        case .onDevice: return "Apple Intelligence"
        case .cloud: return "OpenAI"
        case .none: return String(localized: "なし")
        }
    }

    // MARK: - 公開 API

    /// 字幕を校正して返す。失敗した部分は入力のまま。例外は投げない
    /// - pauseReporter: クラウドのリクエストがバックグラウンド待ちになったときの通知先(任意)
    static func polish(_ cues: [SubtitleCue], language: TranscriptionLanguage, settings: AppSettings,
                       pauseReporter: BackgroundPauseReporter? = nil) async -> [SubtitleCue] {
        await polishReportingFailure(cues, language: language, settings: settings, pauseReporter: pauseReporter).cues
    }

    /// polish と同じ。加えて、失敗(ポイント不足・ログインの期限切れ・通信エラーなど)のために直せなかった字幕があるときは、
    /// その理由を failure で返す(全部直せた・AI を使わない設定・キャンセルのときは nil)。
    /// 文字起こしのあとの仕上げは失敗しても字幕はそのまま出すので、呼び出し側がこの理由を画面に出す(前は黙って仕上げ前の字幕になっていた)
    static func polishReportingFailure(_ cues: [SubtitleCue], language: TranscriptionLanguage, settings: AppSettings,
                                       pauseReporter: BackgroundPauseReporter? = nil) async
        -> (cues: [SubtitleCue], failure: SubtitlePolisherError?) {
        // 前の実行の失敗を、早く返るときも残さない(画面が古い理由を見せないように)
        setLastError(nil)
        guard !cues.isEmpty else { return (cues: cues, failure: nil) }
        let engine = resolveEngine(settings: settings)
        guard engine != .none else { return (cues: cues, failure: nil) }

        let instructions = polishInstructions(language: language)
        let header = polishPromptHeader(language: language)
        let apiKey = settings.cloudCredential
        let texts: [String] = cues.map { $0.text }
        let network = CloudRequestState(pauseReporter: pauseReporter)

        let replies = await runBatches(count: cues.count, engine: engine, readsContinuation: true) { indices in
            let prompt = SubtitlePolisher.itemsPrompt(header: header, items: indices.map { ($0, texts[$0]) })
            return await SubtitlePolisher.generate(engine: engine, instructions: instructions, prompt: prompt,
                                                   apiKey: apiKey, network: network)
        }
        if Task.isCancelled { return (cues: cues, failure: nil) }
        // 1 件も直しが返らなかった: 応答は届いたのに読めなかっただけ(失敗の記録が無い)なら、その旨を理由にする
        if replies.isEmpty { setUnreadableReplyErrorIfNeeded() }
        // 直しが返らなかった字幕があるときだけ理由を返す(端末内 AI が 1 度失敗しても、半分に割った送り直しで全部直せたなら失敗ではない)。
        // エラーは無かったのに一部の行だけ返事に無かったときも、何件そのままなのかを伝える(前は黙って直す前のままだった)
        let left = cues.count - replies.count
        let failure: SubtitlePolisherError? = left > 0
            ? (lastError ?? .failed(String(localized: "\(left) 件は直す前のままです")))
            : nil
        if replies.isEmpty { return (cues: cues, failure: failure) }
        return (cues: apply(replies, to: cues, language: language), failure: failure)
    }

    /// 字幕を翻訳して translatedText に入れる(本文・時刻・単語は変えない)。
    /// エンジンが無い / 1 件も翻訳できなかったときは nil(理由は lastError。キャンセルのときだけ nil のまま)。
    /// - userInitiated: 利用者が押して始めた翻訳(字幕の画面の「AI翻訳」)なら true → resolveExplicitEngine で
    ///   「使わない」でも Apple Intelligence か、ポイント / API キーのクラウドを使う。
    ///   false(文字起こしの「＋訳」など、利用料を知らせずに走るもの)は自動の仕上げと同じ判定
    static func translate(_ cues: [SubtitleCue], from language: TranscriptionLanguage, toEnglish: Bool,
                          settings: AppSettings, userInitiated: Bool = false) async -> [SubtitleCue]? {
        // 前の実行の失敗を、早く返るときも残さない(画面が古い理由を見せないように)
        setLastError(nil)
        guard !cues.isEmpty else { return nil }
        let engine = userInitiated ? resolveExplicitEngine(settings: settings) : resolveEngine(settings: settings)
        guard engine != .none else {
            setLastError(.noEngine)
            return nil
        }

        let instructions = translationInstructions(source: language, toEnglish: toEnglish)
        let header = toEnglish ? "Translate the following subtitles."
                               : "次の字幕を翻訳してください。"
        let apiKey = settings.cloudCredential
        let texts: [String] = cues.map { $0.text }
        let network = CloudRequestState(pauseReporter: nil, usage: .translate)
        // 文の途中で分かれた字幕は、印を付けて 1 つの文として訳させる(「最近」「iPhoneの」を 1 件ずつ訳すと、つながらない訳になる)
        let continuing = continuingIndices(cues, language: language)
        let mark = toEnglish ? continuesMarkEnglish : continuesMarkJapanese

        let replies = await runBatches(count: cues.count, engine: engine) { indices in
            // 次の行がいっしょに送る中に無いとき(1 回に送る分の最後の行など)は、続きが見えないので印を付けない
            let sent = Set(indices)
            let inBatch = continuing.filter { sent.contains($0) && sent.contains($0 + 1) }
            let prompt = SubtitlePolisher.itemsPrompt(header: header, items: indices.map { ($0, texts[$0]) },
                                                      continuing: inBatch, mark: mark)
            return await SubtitlePolisher.generate(engine: engine, instructions: instructions, prompt: prompt,
                                                   apiKey: apiKey, network: network)
        }
        if Task.isCancelled { return nil }

        var result = cues
        var count = 0
        for (index, text) in replies where index >= 0 && index < result.count {
            // 印を書いてしまった訳からは外す
            let cleaned = text.replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: continuesMarkEnglish, with: "")
                .replacingOccurrences(of: continuesMarkJapanese, with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { continue }
            result[index].translatedText = cleaned
            count += 1
        }
        guard count > 0 else {
            setUnreadableReplyErrorIfNeeded()
            return nil
        }
        return result
    }

    /// 文章(字幕をつないだものなど)を日本語 2〜3 文に要約する。
    /// エンジンが無い / 失敗したときは nil(例外は投げない)
    static func summarize(_ text: String, settings: AppSettings) async -> String? {
        // 前の実行の失敗を、早く返るときも残さない(画面が古い理由を見せないように)
        setLastError(nil)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let engine = resolveEngine(settings: settings)
        guard engine != .none else {
            setLastError(.noEngine)
            return nil
        }

        let limit = (engine == .onDevice) ? 2500 : 12000
        let body = trimmed.count > limit ? String(trimmed.prefix(limit)) : trimmed
        let instructions = """
        あなたは動画の内容を短く伝える編集者です。与えられた文章(動画の字幕をつないだもの)を、日本語で 2〜3 文(合計 120 文字以内)に要約します。
        - 事実関係を変えない。文章に無い情報は足さない
        - 出力は JSON オブジェクトのみ。形式: {"summary":"要約"}
        """
        let prompt = "次の文章を要約してください。\n\n" + body
        guard let raw = await generate(engine: engine, instructions: instructions, prompt: prompt,
                                       apiKey: settings.cloudCredential,
                                       network: CloudRequestState(pauseReporter: nil, usage: .summary))?.text else { return nil }
        if Task.isCancelled { return nil }
        if let object = extractJSON(raw) as? [String: Any] {
            for key in ["summary", "text", "result", "output"] {
                if let value = object[key] as? String {
                    let cleaned = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !cleaned.isEmpty { return cleaned }
                }
            }
        }
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    // MARK: - プロンプト

    private static func polishInstructions(language: TranscriptionLanguage) -> String {
        switch language {
        case .japanese:
            return """
            あなたは動画字幕の校正者です。音声認識で作られた日本語の字幕を、意味を変えずに読みやすく整えます。
            ルール:
            - 音声認識の聞き間違いは、文脈から元の言葉に直す。音が抜けた言葉・似た音に化けた言葉を見落とさない。例:「こばは」→「こんばんは」、「ちゃと」→「ちゃんと」、「ありがとございます」→「ありがとうございます」、「おねがしします」→「お願いします」。あいさつやよく使う言葉は、意味の通らない形になっていたら必ず直す。固有名詞・数字は確信があるときだけ直す
            - 句読点(、。)を自然に補う。「あのー」「えーと」などのフィラーや言い直しは削る
            - 相づち・感動詞(「うん」「うんうん」「ふーん」「へえ」「ほう」「ああ」「はい」だけの返事など)は削る
            - ローマ字で書かれた相づち・感動詞(hun, hmm, hm, mm, uh, um, ah, oh, eh, huh, un, nn など)は誤認識なので削る
            - 内容は絶対に追加しない。要約・意訳・敬語への言い換えもしない。話し言葉の語尾はそのまま残す
            - 字幕の数と番号は入力と同じにする(複数の字幕を 1 つにまとめない)
            - 話す間があいて、1 つの文が複数の字幕に分かれていることがある。字幕が文の途中で終わり、次の番号の字幕に同じ文が続くときは、その字幕に "c":true を付け、終わりに「。」を付けない(次の字幕の言葉は入れない)。文がそこで終わる字幕と、最後の番号の字幕には付けない
            - 1 つの字幕は日本語で約 26 文字以内にする。長すぎるときだけ、文節の切れ目(読点・助詞の後など、単語の途中ではない位置)に改行(\\n)を 1 つ入れて 2 つに分ける
            - フィラーや相づちだけで意味の無い字幕は空文字列 "" にする
            - 出力は JSON オブジェクトのみ。形式: {"items":[{"i":番号,"t":"字幕"}, {"i":番号,"t":"字幕","c":true}, ...]}
            """
        case .english:
            return """
            You are a subtitle editor. Clean up English subtitles produced by speech recognition without changing their meaning.
            Rules:
            - Fix speech-recognition mistakes from context: words with dropped or swapped sounds (for example "thank yo" -> "thank you", "probly" -> "probably"). Always fix greetings and common words that came out as non-words. Change names and numbers only when you are sure.
            - Add natural punctuation and capitalization. Remove fillers (um, uh, you know) and false starts.
            - Do not add, summarize, or paraphrase content. Keep the speaker's wording.
            - Keep the same number of subtitles and the same numbering (never merge subtitles).
            - A pause can split one sentence across subtitles. If a subtitle stops in the middle of a sentence and the next numbered subtitle continues the same sentence, add "c":true to it and do not end it with a period (never copy words from the next subtitle). Do not add it to a subtitle that ends a sentence, or to the last subtitle.
            - Only if a subtitle is too long, insert exactly one line break (\\n) at a sentence boundary to split it in two.
            - If a subtitle is only filler with no meaning, return an empty string "".
            - Output JSON only, in the form: {"items":[{"i":number,"t":"subtitle"}, {"i":number,"t":"subtitle","c":true}, ...]}
            """
        }
    }

    private static func polishPromptHeader(language: TranscriptionLanguage) -> String {
        switch language {
        case .japanese: return "次の字幕を校正してください。番号: 本文 の形式です。"
        case .english: return "Clean up the following subtitles. Each line is number: text."
        }
    }

    private static func translationInstructions(source: TranscriptionLanguage, toEnglish: Bool) -> String {
        if toEnglish {
            return """
            You translate video subtitles from \(source == .japanese ? "Japanese" : "English") into natural, concise English suitable for on-screen captions.
            - Keep the same numbering and the same number of items.
            - A line that ends with "\(continuesMarkEnglish)" stops in the middle of a sentence and continues in the next number. Translate the whole sentence first, then divide the translation across those numbers in natural English order, so that reading them in sequence gives one correct sentence. Every part must be non-empty, nothing is repeated, and the mark itself is not written.
            - Translate every other subtitle on its own.
            - Keep names and numbers. Do not add explanations.
            - Output JSON only, in the form: {"items":[{"i":number,"t":"translation"}, ...]}
            """
        }
        return """
        あなたは動画字幕の翻訳者です。\(source == .english ? "英語" : "日本語")の字幕を、画面に表示する字幕として自然で簡潔な日本語に翻訳します。
        - 番号と件数は入力と同じにする
        - 終わりに「\(continuesMarkJapanese)」が付いた行は文の途中で、次の番号に文が続く。まず文全体を訳し、その訳を同じ番号の数に、日本語として自然な順で分ける(順に読むと 1 つの正しい文になるように)。どの番号も空にしない。同じ言葉を繰り返さない。印そのものは書かない
        - それ以外の字幕は、字幕ごとに翻訳する
        - 固有名詞・数字はそのまま。説明は加えない
        - 出力は JSON オブジェクトのみ。形式: {"items":[{"i":番号,"t":"訳文"}, ...]}
        """
    }

    /// 翻訳の入力で、文が次の字幕に続く行の終わりに付ける印
    static let continuesMarkEnglish = "(continues)"
    static let continuesMarkJapanese = "(続く)"

    /// continuing: 文が次の番号に続く行(終わりに mark を付ける。翻訳だけ)
    private static func itemsPrompt(header: String, items: [(Int, String)],
                                    continuing: Set<Int> = [], mark: String = "") -> String {
        var lines: [String] = [header, ""]
        for (index, text) in items {
            let flat = text.replacingOccurrences(of: "\r", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            lines.append(continuing.contains(index) ? "\(index): \(flat) \(mark)" : "\(index): \(flat)")
        }
        return lines.joined(separator: "\n")
    }

    /// 文の途中で終わり、次の字幕に文が続く字幕の番号(翻訳で、分かれた文をまとめて訳させるため)。
    /// 日本語は助詞で終わる字幕(endsMidSentence)。加えて、字幕に句読点が付いている(3 割以上が文末の記号で終わる)ときは、
    /// 文末の記号で終わらない字幕も途中と見なす。句読点の無い字幕(仕上げをしていない)では、助詞だけで決める。
    /// 最後の字幕と、次の字幕まで 8 秒より長くあく字幕は続かない
    static func continuingIndices(_ cues: [SubtitleCue], language: TranscriptionLanguage) -> Set<Int> {
        guard cues.count >= 2 else { return [] }
        let ended = cues.map { SubtitleSegmenter.endsWithSentencePunctuation($0.text) }
        let punctuated = Double(ended.filter { $0 }.count) >= Double(cues.count) * 0.3
        var result: Set<Int> = []
        for index in 0..<(cues.count - 1) {
            let text = cues[index].text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, cues[index + 1].start - cues[index].end <= 8 else { continue }
            let byParticle = language == .japanese && endsMidSentence(text)
            let byPunctuation = punctuated && !ended[index]
            if byParticle || byPunctuation { result.insert(index) }
        }
        return result
    }

    // MARK: - バッチ実行

    /// count 件をエンジンごとのバッチサイズで処理し、index → 応答テキストを集める。
    /// 読めなかった分は頼み直す(process)。クラウドは最大 cloudMaxConcurrentBatches 本を同時に処理する。
    /// 結果はバッチ順にまとめる
    /// readsContinuation: 応答の "c":true(文が次の字幕に続く)を読み、応答テキストの終わりに continuationMarker を付ける(校正だけ)
    private static func runBatches(count: Int, engine: ResolvedEngine, readsContinuation: Bool = false,
                                   generate: @escaping @Sendable ([Int]) async -> Reply?) async -> [Int: String] {
        let size = max(1, batchSize(for: engine))
        let maxConcurrent = maxConcurrentBatches(for: engine)
        let batches: [[Int]] = stride(from: 0, to: count, by: size).map { (first: Int) -> [Int] in
            Array(first..<min(count, first + size))
        }
        guard !batches.isEmpty else { return [:] }

        var perBatch: [[Int: String]] = []
        if maxConcurrent <= 1 || batches.count == 1 {
            // 1 本ずつ(端末内モデルは同時に 1 セッションだけ)
            for indices in batches {
                if Task.isCancelled { return [:] }
                let got = await SubtitlePolisher.process(indices: indices, depth: 0, engine: engine,
                                                         readsContinuation: readsContinuation, generate: generate)
                perBatch.append(got)
            }
        } else {
            let batchCount = batches.count
            let limit = maxConcurrent
            perBatch = await withTaskGroup(of: (Int, [Int: String]).self, returning: [[Int: String]].self) { group in
                var collected = [[Int: String]](repeating: [:], count: batchCount)
                var launched = 0
                var finished = 0
                while finished < batchCount {
                    while launched < batchCount, launched - finished < limit, !Task.isCancelled {
                        let batchIndex = launched
                        let indices = batches[batchIndex]
                        group.addTask {
                            let got = await SubtitlePolisher.process(indices: indices, depth: 0, engine: engine,
                                                                     readsContinuation: readsContinuation,
                                                                     generate: generate)
                            return (batchIndex, got)
                        }
                        launched += 1
                    }
                    guard let item = await group.next() else { break }
                    collected[item.0] = item.1
                    finished += 1
                }
                return collected
            }
        }
        if Task.isCancelled { return [:] }

        var replies: [Int: String] = [:]
        for got in perBatch {
            replies.merge(got) { _, new in new }
        }
        return replies
    }

    /// indices を 1 回のリクエストで処理し、index → 応答テキストを返す。
    /// 返事に無かった行(長すぎて途中で切れた・読めなかった)は、利用料が目安を超えないとき(mayAskAgain)だけ頼み直す
    /// (maxSplitDepth まで)。前は読めない返事のたびに半分ずつ送り直し、そのたびにポイントを引いていた(80 件で目安の 3 倍まで)。
    /// 応答が無かった(通信・サーバーのエラー・ポイント不足・ログインの期限切れ)ときは、クラウドは諦める。
    /// 端末内モデルはコンテキスト超過で失敗(nil)することがあるので、1 件も読めなければ半分に割る
    static func process(indices: [Int], depth: Int, engine: ResolvedEngine, readsContinuation: Bool = false,
                        generate: ([Int]) async -> Reply?) async -> [Int: String] {
        if Task.isCancelled || indices.isEmpty { return [:] }
        let reply = await generate(indices)
        var valid: [Int: String] = [:]
        if let reply, let parsed = parseItems(reply.text, readsContinuation: readsContinuation) {
            let asked = Set(indices)
            valid = parsed.filter { asked.contains($0.key) }
        }
        let missing = indices.filter { valid[$0] == nil }
        guard !missing.isEmpty, depth < maxSplitDepth(for: engine) else { return valid }
        if engine != .onDevice || !valid.isEmpty {
            // 残りだけを 1 回で頼み直す(半分に割ると、その数だけ利用料がかかる)
            guard reply?.mayAskAgain == true else { return valid }
            let rest = await process(indices: missing, depth: depth + 1, engine: engine,
                                     readsContinuation: readsContinuation, generate: generate)
            return valid.merging(rest) { _, new in new }
        }
        guard indices.count > 4 else { return [:] }
        let mid = indices.count / 2
        let left = await process(indices: Array(indices[0..<mid]), depth: depth + 1, engine: engine,
                                 readsContinuation: readsContinuation, generate: generate)
        let right = await process(indices: Array(indices[mid...]), depth: depth + 1, engine: engine,
                                  readsContinuation: readsContinuation, generate: generate)
        return left.merging(right) { _, new in new }
    }

    // MARK: - 生成

    private static func generate(engine: ResolvedEngine, instructions: String, prompt: String, apiKey: String,
                                 network: CloudRequestState) async -> Reply? {
        switch engine {
        case .onDevice:
            return await generateOnDevice(instructions: instructions, prompt: prompt).map { Reply(text: $0, mayAskAgain: true) }
        case .cloud:
            return await chatCompletion(instructions: instructions, prompt: prompt, apiKey: apiKey, network: network)
        case .none:
            return nil
        }
    }

    private static func generateOnDevice(instructions: String, prompt: String) async -> String? {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            do {
                let session = LanguageModelSession(instructions: instructions)
                let response = try await session.respond(to: prompt, options: GenerationOptions(temperature: 0.2))
                return response.content
            } catch {
                if error is CancellationError { return nil }
                setLastError(.failed(String(localized: "端末内 AI: \(error.localizedDescription)")))
                return nil
            }
        }
        #endif
        setLastError(.failed(String(localized: "端末内 AI はこの端末では利用できません")))
        return nil
    }

    /// OpenAI Chat Completions を呼んで本文を返す。失敗したら nil(例外は投げない)。
    /// 一時的な通信エラーは、送信中にバックグラウンドへ入っていたならフォアグラウンドに戻るまで待って送り直し(回数に数えない)、
    /// フォアグラウンドなら 2・4・8・16 秒おいて合計 TransientNetworkRetry.maxAttempts 回まで送り直す。
    /// 使い切ったら network に記録し、同じ実行の残りのリクエストはすぐに諦める
    private static func chatCompletion(instructions: String, prompt: String, apiKey: String,
                                       network: CloudRequestState) async -> Reply? {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            setLastError(.notConfigured)
            return nil
        }
        let payload: [String: Any] = [
            "model": cloudModel,
            "temperature": 0.2,
            "response_format": ["type": "json_object"],
            "messages": [
                ["role": "system", "content": instructions],
                ["role": "user", "content": prompt],
            ],
        ]
        let viaServer = CloudAIGateway.usesPoints
        let endpoint = cloudEndpoint
        guard viaServer == (endpoint.host != "api.openai.com"),
        key == CloudAIGateway.credential.trimmingCharacters(in: .whitespacesAndNewlines),
        let body = try? JSONSerialization.data(withJSONObject: DirectOpenAI.chat(payload, points: viaServer))
        else { return nil }
        // 通信の途中でバックグラウンドへ入ったかを判定できるように、監視を始めておく
        await BackgroundEpoch.install()

        /// フォアグラウンドで起きた一時的な通信エラーの回数
        var networkFailures = 0
        // 再送時にも最初の宛先と本文を使う。
        // 送り直しの印(ポイントのサーバーへ送るときだけ付ける)。このバッチを送り直す間は同じ値を使う(本文も同じ)。
        // サーバーは、同じ印・同じ本文でもうポイントを確保していれば、二重に確保しない(server/src/index.js の chargedRepeat)
        let requestID = UUID().uuidString

        while true {
            if Task.isCancelled || network.hasGivenUp { return nil }
            // 画面ロック中などは新しいリクエストを始めず、フォアグラウンドに戻るまで待つ
            do {
                try await AppForegroundWaiter.wait(reporter: network.pauseReporter)
            } catch {
                return nil
            }
            // 待っている間に、ほかのバッチが諦めた(ログインの期限切れなど)か、送り先が変わった(サインアウト)ならやめる
            if Task.isCancelled || network.hasGivenUp || CloudAIGateway.usesPoints != viaServer { return nil }

            // リクエストは送るたびに作り直す
            var request = URLRequest(url: endpoint)
            request.httpMethod = "POST"
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            // TestFlight 版の印(ポイントのサーバーへ送るときだけ)。サーバーは、終了する AI の後継モデルをまずテスト版だけで試す
            // (server/src/index.js の MODEL_SUCCESSORS、wrangler.toml の OPENAI_SUCCESSORS = "test")
            if viaServer, AdsManager.usesTestAds {
                request.setValue("1", forHTTPHeaderField: "x-vm-test-build")
            }
            if viaServer {
                request.setValue(requestID, forHTTPHeaderField: "x-vm-request-id")
            }
            request.httpBody = body
            request.timeoutInterval = 120

            // 送信のたびに読み直す(前後で変わったら、この送信の間にバックグラウンドへ入った)
            let epochBefore = BackgroundEpoch.current
            let received: (Data, URLResponse)
            do {
                received = try await URLSession.shared.data(for: request)
            } catch {
                if error is CancellationError || Task.isCancelled { return nil }
                // Task がキャンセルされていない .cancelled や NSPOSIXErrorDomain の接続中断(53 など)は、
                // 画面ロックなどでシステムが通信を打ち切ったもの → 一時的
                guard TransientNetworkRetry.isTransient(error) else {
                    setLastError(.failed(String(localized: "通信エラー: \(error.localizedDescription)")))
                    return nil
                }
                if AppLifecycle.shared.isInBackground || BackgroundEpoch.current != epochBefore {
                    // 画面ロックなどで切れた(戻ってから失敗が届いた場合も含む)
                    // → ループの先頭で戻るまで待ってから送り直す(回数に数えない)
                    continue
                }
                networkFailures += 1
                if networkFailures >= TransientNetworkRetry.maxAttempts {
                    network.giveUp()
                    setLastError(.failed(String(localized: "通信エラー: \(error.localizedDescription)")))
                    return nil
                }
                do {
                    try await Task.sleep(nanoseconds: TransientNetworkRetry.delayNanoseconds(afterFailures: networkFailures))
                } catch {
                    return nil
                }
                continue
            }

            let (data, response) = received
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else {
                switch status {
                case 401 where viaServer:
                    // ポイント(サーバー)のログインの期限切れ。送ったトークンが今のものならサインアウトし、残りのバッチも送らない
                    // (サインアウトより先に止める。止める前に次のバッチが OpenAI 宛てにセッショントークンを送らないように)
                    network.giveUp()
                    await MainActor.run { AccountService.shared.handleSessionExpired(sentToken: key) }
                    setLastError(.sessionExpired)
                case 401: setLastError(.invalidAPIKey)
                case 402:
                if viaServer { network.pointStop.report() }
                    // ポイント不足は他のバッチも同じなので、残りは送らない
                    network.giveUp()
                    setLastError(.insufficientPoints)
                case 429: setLastError(.failed(String(localized: "利用上限です")))
                default:
                    let summary = viaServer ? String(localized: "サーバーがエラーを返しました(\(status))")
                                            : String(localized: "OpenAI がエラーを返しました(\(status))")
                    let detail = CloudAIErrorBody(data: data).displayMessage
                    setLastError(.failed(detail.isEmpty ? summary : summary + ": " + detail))
                }
                return nil
            }
            guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = root["choices"] as? [[String: Any]],
                  let message = choices.first?["message"] as? [String: Any],
                  let content = message["content"] as? String else {
                setLastError(.failed(String(localized: "OpenAI の応答を読み取れませんでした")))
                return nil
            }
            // 途中で切れた返事などの分は、サーバーがポイントを戻して印を付ける(server/src/index.js の chat)。
            // 自分の API キーのときは、JSON として読めない返事だけ頼み直す
            let givenBack = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "x-vm-refunded") == "1"
            return Reply(text: content, mayAskAgain: viaServer ? givenBack : extractJSON(content) == nil)
        }
    }

    // MARK: - 応答の解析

    /// {"items":[{"i":0,"t":"..."}]} / [{"i":..}] / {"0":"..."} のいずれも受け付ける
    /// 応答テキストの終わりに付ける印(文が次の字幕に続く。apply が読んで外す)。字幕の文には出てこない制御文字
    static let continuationMarker = "\u{1F}c"

    /// readsContinuation のときは、"c":true の付いた項目のテキストの終わりに continuationMarker を付ける。
    /// 長すぎて途中で切れた返事からは、終わりまで書けている項目だけを読む
    static func parseItems(_ raw: String, readsContinuation: Bool = false) -> [Int: String]? {
        guard let object = extractJSON(raw) else {
            return texts(of: completeObjects(in: raw), readsContinuation: readsContinuation)
        }
        var array: [Any]? = object as? [Any]
        if array == nil, let dict = object as? [String: Any] {
            for key in ["items", "cues", "results", "subtitles", "data", "output"] {
                if let candidate = dict[key] as? [Any] {
                    array = candidate
                    break
                }
            }
            if array == nil {
                let anyArray = dict.values.first(where: { $0 is [Any] })
                array = anyArray as? [Any]
            }
            if array == nil {
                var map: [Int: String] = [:]
                for (key, value) in dict {
                    if let index = Int(key.trimmingCharacters(in: .whitespaces)), let text = value as? String {
                        map[index] = text
                    }
                }
                return map.isEmpty ? nil : map
            }
        }
        guard let items = array else { return nil }
        return texts(of: items, readsContinuation: readsContinuation)
    }

    /// 途中で切れた JSON の中から、閉じている { … }(中に { を含まないもの)を順に取り出す
    static func completeObjects(in raw: String) -> [Any] {
        let scalars = raw.unicodeScalars
        var objects: [Any] = []
        var start: String.UnicodeScalarView.Index? = nil
        var inString = false
        var escaped = false
        var index = scalars.startIndex
        while index < scalars.endIndex {
            let scalar = scalars[index]
            let next = scalars.index(after: index)
            if inString {
                if escaped {
                    escaped = false
                } else if scalar == "\\" {
                    escaped = true
                } else if scalar == "\"" {
                    inString = false
                }
            } else if scalar == "\"" {
                inString = true
            } else if scalar == "{" {
                start = index
            } else if scalar == "}", let from = start {
                let slice = String(String.UnicodeScalarView(scalars[from..<next]))
                if let data = slice.data(using: .utf8), let object = try? JSONSerialization.jsonObject(with: data) {
                    objects.append(object)
                }
                start = nil
            }
            index = next
        }
        return objects
    }

    /// 返事の項目(番号と文)→ 番号ごとの文(1 件も無ければ nil)
    private static func texts(of items: [Any], readsContinuation: Bool) -> [Int: String]? {
        var result: [Int: String] = [:]
        for case let item as [String: Any] in items {
            let index = intValue(item["i"]) ?? intValue(item["index"]) ?? intValue(item["id"]) ?? intValue(item["n"])
            let text = (item["t"] as? String) ?? (item["text"] as? String) ?? (item["subtitle"] as? String)
                ?? (item["translation"] as? String)
            guard let index, let text else { continue }
            let continues = readsContinuation && ((item["c"] as? Bool) == true || (item["c"] as? String)?.lowercased() == "true")
            result[index] = continues ? text + continuationMarker : text
        }
        return result.isEmpty ? nil : result
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let i = value as? Int { return i }
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String, let i = Int(s.trimmingCharacters(in: .whitespaces)) { return i }
        return nil
    }

    /// 応答テキストから JSON(オブジェクトか配列)を取り出す。コードフェンスや前後の説明文があっても可。
    /// ScriptWriter など他の AI 機能からも使う
    static func extractJSON(_ raw: String) -> Any? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```") {
            if let firstNewline = text.firstIndex(of: "\n") {
                text = String(text[text.index(after: firstNewline)...])
            }
            if let fence = text.range(of: "```", options: .backwards) {
                text = String(text[..<fence.lowerBound])
            }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let data = text.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) {
            return object
        }
        let openers: [Character] = ["{", "["]
        guard let startIndex = text.firstIndex(where: { openers.contains($0) }) else { return nil }
        let closer: Character = (text[startIndex] == "{") ? "}" : "]"
        guard let endIndex = text.lastIndex(of: closer), endIndex > startIndex else { return nil }
        let slice = String(text[startIndex...endIndex])
        guard let data = slice.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    // MARK: - 適用

    private static func apply(_ replies: [Int: String], to cues: [SubtitleCue], language: TranscriptionLanguage) -> [SubtitleCue] {
        var result: [SubtitleCue] = []
        result.reserveCapacity(cues.count)
        // AI が「文が次の字幕に続く」と答えた字幕の id(直しを使った字幕だけ。分けたときは最後の 1 件)
        var continuing: Set<UUID> = []
        for (index, cue) in cues.enumerated() {
            guard var reply = replies[index] else {
                result.append(cue)
                continue
            }
            let continues = reply.hasSuffix(continuationMarker)
            if continues { reply.removeLast(continuationMarker.count) }
            let original = cue.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let stripped = stripLeadingIndex(reply.replacingOccurrences(of: "\r", with: ""), index: index)
            let pieces = stripped.components(separatedBy: "\n")
                .map { SubtitleSegmenter.cleanCueText($0) }
                .filter { !$0.isEmpty }

            if pieces.isEmpty {
                // 空 → フィラーだけの短い字幕なら削除、長いものは念のため元のまま
                if original.count <= 8 { continue }
                result.append(cue)
                continue
            }

            let joined = pieces.joined(separator: language == .japanese ? "" : " ")
            // 前後の字幕の本文(AI が字幕をまとめて番号がずれると、隣の字幕の文がこの字幕に入ってくる)
            let previous = index > 0 ? cues[index - 1].text : ""
            let next = index + 1 < cues.count ? cues[index + 1].text : ""
            guard isPlausible(original: original, candidate: joined, previous: previous, next: next) else {
                result.append(cue)
                continue
            }

            if pieces.count == 1 || cue.duration < 1.6 {
                result.append(retexted(cue, newText: pieces.count == 1 ? pieces[0] : joined, language: language))
            } else {
                result.append(contentsOf: split(cue, into: Array(pieces.prefix(3)), language: language))
            }
            if continues, let last = result.last { continuing.insert(last.id) }
        }
        // AI が「次に続く」と答えなくても、助詞で終わる字幕は文の途中と見なす(AI は「東京は。」と句点を付けるだけで、
        // 続くとは答えないことがあった。1.12.113)
        if language == .japanese {
            for cue in result where endsMidSentence(cue.text) {
                continuing.insert(cue.id)
            }
        }
        return joinContinued(result, continuing: continuing, language: language)
    }

    /// 文がここで終わらない助詞(この字で終わる字幕は、次の字幕に文が続く)
    private static let midSentenceParticles: Set<Character> = ["は", "が", "を", "に", "へ", "も", "や", "と"]
    /// 助詞の字で終わるが、文の終わりにもなる言い方(あいさつ・言いさし)。ここで終わる字幕はそのままにする
    private static let sentenceFinalEndings: [String] = [
        "こんにちは", "こんばんは", "では", "または",
        "かも", "とも", "のに", "ように", "ために", "くせに", "わりに", "ことに",
        "ですが", "ますが", "だが", "たが", "んだが", "けれども", "けども",
        "だと", "かと", "すると", "なんと", "ちゃんと", "きっと", "もっと", "ずっと", "やっと", "ちょっと", "ほっと",
        "とは", "には", "かは",
    ]

    /// 日本語の字幕が文の途中で終わっているか(終わりの句読点を除いて、助詞で終わる)。
    /// 「の」は「〜なの。」「行くの?」のように文の終わりにもなるので、前がひらがなでないとき(「iPhoneの」「私の」)だけ。
    /// ? ! で終わる字幕は、そこで文が終わっている
    static func endsMidSentence(_ text: String) -> Bool {
        var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let last = body.last, "？?！!…".contains(last) { return false }
        while let last = body.last, "。.．、,，".contains(last) || last.isWhitespace {
            body.removeLast()
        }
        guard body.count >= 2, let last = body.last else { return false }
        if sentenceFinalEndings.contains(where: { body.hasSuffix($0) }) { return false }
        if midSentenceParticles.contains(last) { return true }
        if last == "の" {
            let before = body[body.index(before: body.index(before: body.endIndex))]
            let isHiragana = before.unicodeScalars.allSatisfy { (0x3040...0x309F).contains($0.value) }
            return !isHiragana
        }
        return false
    }

    // MARK: - 文の途中で分かれた字幕

    /// つなぐのは、間がこれ以下のときだけ(秒)。これより長い間をまたぐと、字幕が話すよりずっと前から出てしまう
    static let continuedJoinMaxGap: Double = 2.0
    /// つないだ字幕の長さの上限(秒。SubtitleSegmenter の 1 件の上限と同じ)
    static let continuedJoinMaxDuration: Double = 6.0

    /// つないだ字幕の文字数の上限(SubtitleSegmenter の 1 件の上限と同じ)
    static func continuedJoinMaxLength(_ language: TranscriptionLanguage) -> Int {
        language == .japanese ? 26 : 42
    }

    /// 話す間があいて 1 つの文が複数の字幕に分かれたもの(continuing = AI が「次に続く」と答えた字幕)を整える。
    /// 間が短く、つないでも 1 件の上限に収まるなら次の字幕とつなぐ。そうでなければ字幕は分けたまま、終わりの句点だけ外す
    /// (「東京は。」「お昼から。」「雨です。」のように、文の途中に「。」が付いていた)。
    /// つなぐかどうかの判断だけを AI に任せ、文と時刻はここで作る(AI に字幕をまとめさせると番号がずれるため)
    static func joinContinued(_ cues: [SubtitleCue], continuing: Set<UUID>, language: TranscriptionLanguage) -> [SubtitleCue] {
        guard !continuing.isEmpty else { return cues }
        var result: [SubtitleCue] = []
        result.reserveCapacity(cues.count)
        // result の最後の字幕が「次に続く」か
        var lastContinues = false
        for cue in cues {
            if lastContinues, let previous = result.last {
                let head = droppingSentencePeriod(previous.text)
                let separator = language == .japanese ? "" : " "
                let joinedText = head + separator + cue.text
                let gap = cue.start - previous.end
                if gap <= continuedJoinMaxGap, cue.start >= previous.start,
                   max(previous.end, cue.end) - previous.start <= continuedJoinMaxDuration,
                   joinedText.count <= continuedJoinMaxLength(language) {
                    result[result.count - 1] = joined(previous, cue, text: joinedText, language: language)
                    lastContinues = continuing.contains(cue.id)
                    continue
                }
                result[result.count - 1] = retexted(previous, newText: head, language: language)
            }
            result.append(cue)
            lastContinues = continuing.contains(cue.id)
        }
        // 最後の字幕が「次に続く」のまま(次が無い)なら、句点はそのまま
        return result
    }

    /// 終わりの句点(。と .)を外す。? ! … は意味があるので残す
    static func droppingSentencePeriod(_ text: String) -> String {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = trimmed.last, last == "。" || last == "." || last == "．" || last == "、" {
            trimmed.removeLast()
        }
        return trimmed.isEmpty ? text : trimmed
    }

    /// 2 つの字幕を 1 件にする(id と始まりは前の字幕、終わりは後ろの字幕)
    private static func joined(_ a: SubtitleCue, _ b: SubtitleCue, text: String, language: TranscriptionLanguage) -> SubtitleCue {
        var merged = a
        merged.end = max(a.end, b.end)
        merged.text = text
        let words = a.words + b.words
        merged.words = words.isEmpty ? [] : rescaleWords(words, newText: text, start: merged.start, end: merged.end, language: language)
        merged.doubtfulWords = a.doubtfulWords + b.doubtfulWords
        merged.issueDismissed = a.issueDismissed && b.issueDismissed
        let fillers = (a.removedFillers?.words ?? []) + (b.removedFillers?.words ?? [])
        merged.removedFillers = fillers.isEmpty ? nil
            : RemovedSubtitleFillers(words: fillers, cueStart: merged.start, cueEnd: merged.end)
        return merged
    }

    /// 「12: 本文」のように番号が混入していたら外す
    private static func stripLeadingIndex(_ text: String, index: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["\(index): ", "\(index):", "\(index). ", "\(index)） ", "\(index)) "] {
            if trimmed.hasPrefix(prefix) {
                return String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            }
        }
        return trimmed
    }

    /// AI の直した文を、この字幕に使ってよいか。
    /// AI(特に端末内の小さいモデル)が字幕をまとめて番号を振り直すと、後ろの字幕の文が 1 つずつ前の字幕に入り、
    /// 字幕が声よりどんどん先に出るようになる(1.12.46 まで)。次のどれかなら使わず、元の文(時刻どおり)のままにする:
    /// - 元の文より大きく長い(内容の追加や、隣の字幕を取り込んだ)/ 大きく短い
    /// - 元の文と似ていない(文字の 2 つ組の重なりで比べる)
    /// - 元の文より、前後の字幕の文のほうに似ている(番号がずれている)
    /// - 元の文に無かった前後の字幕の文が、まるごと入っている(「お昼から」が「お昼から。雨です。」になり、
    ///   次の字幕「雨です。」と同じ言葉が 2 回出ていた。短い字幕では長さと似ている度合いの確認を通ってしまう。1.12.112 まで)
    static func isPlausible(original: String, candidate: String, previous: String = "", next: String = "") -> Bool {
        let a = normalizedForComparison(original).count
        let b = normalizedForComparison(candidate).count
        guard b > 0, candidate.count <= 240 else { return false }
        // 校正は句読点を足し、フィラーを削るだけなので、元より大きく長くはならない
        if b > max(Int((Double(a) * 1.5).rounded(.up)) + 2, a + 4) { return false }
        if a >= 6, Double(b) < Double(a) * 0.35 { return false }
        let own = similarity(original, candidate)
        if a >= 4, own < 0.35 { return false }
        for neighbor in [previous, next] where normalizedForComparison(neighbor).count >= 2 {
            if similarity(neighbor, candidate) > own + 0.05 { return false }
        }
        if absorbsNeighbor(original: original, candidate: candidate, previous: previous, next: next) { return false }
        return true
    }

    /// 直した文が、隣の字幕の文をまるごと取り込んでいるか(元の文には無かったもの)。
    /// 次の字幕の文は終わりに、前の字幕の文は頭に付く。2 文字以下の隣の文は、たまたま含まれることがあるので見ない
    static func absorbsNeighbor(original: String, candidate: String, previous: String, next: String) -> Bool {
        let own = String(normalizedForComparison(original))
        let fixed = String(normalizedForComparison(candidate))
        let after = String(normalizedForComparison(next))
        if after.count >= 3, fixed.count > after.count, fixed.hasSuffix(after), !own.contains(after) { return true }
        let before = String(normalizedForComparison(previous))
        if before.count >= 3, fixed.count > before.count, fixed.hasPrefix(before), !own.contains(before) { return true }
        return false
    }

    /// 比べるための形(小文字にして、空白・句読点・記号を除く)
    private static func normalizedForComparison(_ text: String) -> [Character] {
        Array(text.lowercased().filter { !$0.isWhitespace && !$0.isPunctuation && !$0.isSymbol })
    }

    /// 2 つの文の似ている度合い(0...1)。文字の 2 つ組(バイグラム)の Dice 係数。1 文字しかないときは文字の重なり
    static func similarity(_ lhs: String, _ rhs: String) -> Double {
        let x = normalizedForComparison(lhs)
        let y = normalizedForComparison(rhs)
        guard !x.isEmpty, !y.isEmpty else { return 0 }
        if x.count < 2 || y.count < 2 {
            let common = Set(x).intersection(Set(y)).count
            return Double(common) / Double(max(Set(x).count, Set(y).count))
        }
        func bigrams(_ chars: [Character]) -> [String: Int] {
            var counts: [String: Int] = [:]
            for i in 0..<(chars.count - 1) {
                counts[String(chars[i]) + String(chars[i + 1]), default: 0] += 1
            }
            return counts
        }
        let bx = bigrams(x)
        let by = bigrams(y)
        var common = 0
        for (gram, count) in bx {
            common += min(count, by[gram] ?? 0)
        }
        return 2 * Double(common) / Double((x.count - 1) + (y.count - 1))
    }

    private static func retexted(_ cue: SubtitleCue, newText: String, language: TranscriptionLanguage) -> SubtitleCue {
        guard cue.text != newText else { return cue }
        var updated = cue
        updated.words = rescaleWords(cue.words, newText: newText, start: cue.start, end: cue.end, language: language)
        updated.text = newText
        return updated
    }

    /// 1 つの cue を pieces に分割(時刻は文字数比、単語は区間ごとに再配分)
    private static func split(_ cue: SubtitleCue, into pieces: [String], language: TranscriptionLanguage) -> [SubtitleCue] {
        let weights = pieces.map { Double(max(1, $0.count)) }
        let total = max(1, weights.reduce(0, +))
        let span = max(0, cue.end - cue.start)
        var cursor = cue.start
        var result: [SubtitleCue] = []
        for (i, piece) in pieces.enumerated() {
            let pieceEnd = (i == pieces.count - 1) ? cue.end : min(cue.end, cursor + span * weights[i] / total)
            var newCue = SubtitleCue(id: i == 0 ? cue.id : UUID(), start: cursor, end: pieceEnd, text: piece)
            newCue.copyAppearance(from: cue)
            if !cue.words.isEmpty {
                let inRange = cue.words.filter { word in
                    let mid = (word.start + word.end) / 2
                    return mid >= cursor && mid < pieceEnd + 0.000_001
                }
                if inRange.isEmpty {
                    newCue.words = TranscriptionTokenUtilities.distributeEvenly(
                        text: piece, start: cursor, end: pieceEnd, language: language.languageCode)
                        .map { SubtitleWord(text: $0.text, start: $0.start, end: $0.end) }
                } else {
                    newCue.words = rescaleWords(inRange, newText: piece, start: cursor, end: pieceEnd, language: language)
                }
            }
            // 取り除いた言いよどみ(言いよどみカットの候補)は、それ以降で終わる最初の字幕に持たせる(SubtitleSegmenter と同じ)
            if let removed = cue.removedFillers {
                let isLast = i == pieces.count - 1
                let fillers = removed.words.filter { word in
                    (isLast || word.end <= pieceEnd) && (i == 0 || word.end > cursor)
                }
                if !fillers.isEmpty {
                    newCue.removedFillers = RemovedSubtitleFillers(words: fillers, cueStart: cursor, cueEnd: pieceEnd)
                }
            }
            result.append(newCue)
            cursor = pieceEnd
        }
        return result
    }

    /// 本文が変わった cue の単語タイミングを新しい本文に合わせる。
    /// 単語数が同じならテキストだけ差し替え、違えば元の単語列の時間範囲に文字数比で配分する
    static func rescaleWords(_ words: [SubtitleWord], newText: String, start: Double, end: Double,
                             language: TranscriptionLanguage) -> [SubtitleWord] {
        guard !words.isEmpty else { return [] }
        let pieces = TranscriptionTokenUtilities.wordPieces(newText, language: language.languageCode)
        guard !pieces.isEmpty else { return [] }
        if pieces.count == words.count {
            var result: [SubtitleWord] = []
            for (word, piece) in zip(words, pieces) {
                result.append(SubtitleWord(text: piece, start: word.start, end: word.end))
            }
            return result
        }
        var rangeStart = max(start, words[0].start)
        var rangeEnd = min(end, words[words.count - 1].end)
        if rangeEnd <= rangeStart + 0.05 {
            rangeStart = start
            rangeEnd = max(end, start + 0.2)
        }
        return TranscriptionTokenUtilities.distributeEvenly(text: newText, start: rangeStart, end: rangeEnd,
                                                            language: language.languageCode)
            .map { SubtitleWord(text: $0.text, start: $0.start, end: $0.end) }
    }
}
