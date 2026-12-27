import Foundation
import AVFoundation
import CoreMedia
import CoreVideo
import VideoToolbox
import UIKit
import Photos
import UserNotifications
import Observation

// =====================================================================
// 動画の書き出し。
//
// パイプライン: AVAssetReader(合成) → AVAssetWriter(.mp4 / .mov)
//   映像: AVAssetReaderVideoCompositionOutput(32BGRA, カスタムコンポジタ) → H.264 / HEVC
//         (preserveHDR + HEVC のときは HLG 10bit を試し、失敗したら SDR に自動で戻す。
//          ただし合成が 8bit SDR のみのため、いまは runExport で preserveHDR を常にオフにしている)
//   音声: AVAssetReaderAudioMixOutput(LPCM, .spectral) → AAC 48kHz 2ch(canvas.audioBitrateKbps)
//   書き出し後に出力ファイルを開き直し、長さと映像トラックの有無を検証する。
//   書き出し中のファイルは tmp/ExportWork(Files アプリに出ない作業フォルダ)に置き、
//   検証に通ってから Documents/Exports に移す(途中で落ちても再生できないファイルが Exports に残らない)。
//   失敗・キャンセル時は作業ファイルを消し、起動時(ExportManager の作成時)にも作業フォルダを空にする。
//
// バックグラウンド:
//   - 書き出し全体を UIApplication.beginBackgroundTask で包む。
//   - iOS 26 以降は ContinuedProcessing.begin(kind: .export) で BGContinuedProcessingTask も開始し、
//     システム UI(ロック画面)に進捗を出しつつ、ロック中・バックグラウンドでも書き出しを続ける。
//     GPU の使用が許可されれば、その間は AppLifecycle.shared.backgroundGPUAllowed が true になり、
//     バックグラウンドでも合成に GPU を使う(許可がなければ CPU)。停止されたら書き出しをキャンセルする。
//   - 継続処理が使えない場合(iOS 26 未満・開始できなかった等)、バックグラウンドに移ってから
//     iOS が許すのは約 30 秒だけ。長い書き出しは
//     その時間内に終わらないので、時間切れ(expirationHandler)で書き出しを安全に中断し、
//     `.failed("バックグラウンドの時間制限で中断しました。…")` にする(クラッシュさせない)。
//     中途半端な mp4 は再生できないため削除するが、progress は中断時点の値を残す。
//     このときは裏へ回った時点でローカル通知「書き出しが止まります / アプリに戻ってください」を出す。
// =====================================================================

/// ExportManager が投げるエラー
enum ExportManagerError: LocalizedError {
    case noOutput
    case photosAccessDenied

    var errorDescription: String? {
        switch self {
        case .noOutput: return String(localized: "書き出したファイルがありません")
        case .photosAccessDenied: return String(localized: "写真ライブラリへの保存が許可されていません。設定アプリから許可してください")
        }
    }
}

/// 書き出し履歴の 1 件(Documents/Exports/history.json に保存)
struct ExportRecord: Identifiable, Equatable, Codable {
    let id: UUID
    /// Exports フォルダ内のファイル名(コンテナのパスが変わっても追えるよう名前だけ保存する)
    let fileName: String
    let date: Date
    /// 長さ(秒)
    let duration: Double
    /// 例: 「16:9 横 1080p 30fps」
    let canvasDescription: String
    /// 書き出したプロジェクト(ProjectLibrary の ID)。以前のバージョンの履歴と、書き出し画面の外から始めたものは nil
    var projectID: UUID? = nil

    var url: URL {
        let directory = (try? ExportManager.exportsDirectory()) ?? FileManager.default.temporaryDirectory
        return directory.appendingPathComponent(fileName)
    }

    /// 動画か(音声だけの m4a は false。「前回と比較」の相手にしない)
    var isVideo: Bool {
        ["mp4", "mov", "m4v"].contains((fileName as NSString).pathExtension.lowercased())
    }
}

/// 書き出しを始めたプロジェクトと、そのときの中身(書き出し画面が渡す)。
/// 履歴のプロジェクト分けと、書き出し画面の結果を別のプロジェクトや編集したあとに出さないために使う
struct ExportSource: Equatable {
    /// ProjectLibrary の ID(分からなければ nil)
    let projectID: UUID?
    /// 始めたときのプロジェクトの中身(縦横同時・SNS パックで比率を変える前のもの)
    let snapshot: ProjectSnapshot
    enum Variant: Equatable {
        case standard
        case pack(landscape: Bool, portrait: Bool, cover: Bool, srt: Bool, chapters: Bool)
        case gif(start: Double, end: Double, fps: Int, width: Int)
        /// 企業確認用の動画(稿の番号と時刻入り。納品の記録には使わない。ReviewCopy.swift)
        case review(number: Int)
    }

    /// 企業確認用の動画か
    var isReviewCopy: Bool {
        if case .review = variant { return true }
        return false
    }
    var variant: Variant = .standard

    enum Status: Equatable { case unavailable, current, changed }

    static func status(finished: Bool, hasFile: Bool, source: Self?, now: Self) -> Status {
        guard finished, hasFile, let source, source.projectID == now.projectID else { return .unavailable }
        return source == now ? .current : .changed
    }
}

/// 書き出しが失敗した理由の種類。失敗を作る場所で決める(翻訳された文言では判定できないので)。
/// 書き出し画面の「次にすること」と、統計の kind(rawValue)に使う
enum ExportFailureKind: String {
    case disk
    case hdr
    case noClips
    /// 読めない素材がある(文に素材の名前と直し方が入っているので、書き出し画面はその文だけを出す)
    case unreadableMedia
    /// ほかのアプリに切り替えて時間切れで止まった(文に理由と次にすることが入っているので、書き出し画面はその文だけを出す)
    case leftApp
    case other

    /// 書き出しの途中で起きたエラーの種類(エラーの文言は端末の言語で変わるので、エラーそのもので見分ける)
    init(error: Error) {
        if let pipelineError = error as? ExportPipelineError, case .hdrUnavailable = pipelineError {
            self = .hdr
        } else if let builderError = error as? CompositionBuilderError, case .unreadableMedia = builderError {
            self = .unreadableMedia
        } else if ExportFailureKind.isOutOfSpace(error) {
            self = .disk
        } else {
            self = .other
        }
    }

    private static func isOutOfSpace(_ error: Error) -> Bool {
        if (error as? AVError)?.code == .diskFull { return true }
        if (error as? CocoaError)?.code == .fileWriteOutOfSpace { return true }
        if (error as? POSIXError)?.code == .ENOSPC { return true }
        if let underlying = (error as NSError).userInfo[NSUnderlyingErrorKey] as? Error {
            return isOutOfSpace(underlying)
        }
        return false
    }
}

@Observable
final class ExportManager {
    static let shared = ExportManager()

    enum State: Equatable {
        case idle, preparing, exporting, finished, failed(String), cancelled
    }

    /// 書き出し完了の全画面広告はここでは出さない(書き出し画面が見えているときだけ ExportView が出す。
    /// 画面を閉じて編集やナレーションの録音に戻ったあとで、裏で終わった書き出しの広告が重ならないように)
    private(set) var state: State = .idle
    /// state が .failed になった理由の種類(書き出し画面の「次にすること」に使う)
    private(set) var failureKind: ExportFailureKind = .other
    /// 0...1
    private(set) var progress: Double = 0
    private(set) var isRunning: Bool = false {
        didSet {
            // 書き出し中は画面の自動ロックを止める(どの画面から書き出しても効くよう、ここで切り替える)
            guard isRunning != oldValue else { return }
            let running = isRunning
            exportOnMain {
                IdleTimerGuard.set(running, for: "export")
            }
        }
    }
    private(set) var lastOutputURL: URL?
    /// 今回の書き出しでできたファイル(縦横同時は 2 本。書き出しを始めるたびに空にする)。
    /// 完了画面の「共有」・写真への保存と、SNS パックの「ファイルを送る」に使う
    private(set) var lastRunOutputURLs: [URL] = []
    /// いちばん最近始めた書き出しの元(書き出し画面が渡したもの)。結果を出してよいプロジェクトかを書き出し画面が確かめる
    private(set) var resultSource: ExportSource?
    private(set) var savedToPhotos: Bool = false
    /// 書き出した動画を写真に保存している途中か(進み具合が 100% のまま止まって見えないよう、画面に出す)
    private(set) var isSavingToPhotos: Bool = false
    /// 縦横同時で 1 本目だけできて、2 本目は止まって作られなかったか(完了の画面でそう伝える)
    private(set) var stoppedAfterFirstJob: Bool = false
    /// 「写真アプリにも保存」で保存できなかったときの理由(縦横同時は 1 本目の分も残す)。保存できたら nil
    private(set) var photoSaveError: String?
    /// photoSaveError が写真ライブラリの許可がないためか(「設定を開く」を出す)
    private(set) var photoSaveNeedsPermission: Bool = false
    /// ユーザー向けの状態表示(日本語)
    private(set) var statusText: String = String(localized: "待機中")
    /// 書き出し履歴(新しい順、最大 20 件。ファイルが無くなったものは除く)
    private(set) var history: [ExportRecord] = []

    private static let historyLimit = 20

    /// 縦横同時書き出しなどで続けて行う 1 本分
    private struct ExportJob {
        let snapshot: ProjectSnapshot
        let saveToPhotos: Bool
        let label: String
    }

    // 以下はメインスレッドからのみ触る
    @ObservationIgnored private var currentPipeline: ExportPipeline?
    @ObservationIgnored private var currentAudioSession: AVAssetExportSession?
    @ObservationIgnored private var cancelRequested = false
    /// いま動いている書き出しの番号。準備中にキャンセルしたら進めて、裏で続いている準備の結果を捨てる
    @ObservationIgnored private var runToken = 0
    /// いまの書き出し(準備中にキャンセルしたら、裏の準備も止める)
    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private var expiredInBackground = false
    @ObservationIgnored private var continuedTaskExpired = false
    @ObservationIgnored private var backgroundTaskID: UIBackgroundTaskIdentifier?
    /// iOS 26+ の継続処理(ロック中も書き出しを続ける)。使えないときは nil
    @ObservationIgnored private var continuedHandle: ContinuedProcessingHandle?
    /// 縦横同時書き出しの全体進捗用(終わった本数 / 全体の本数)
    @ObservationIgnored private var jobsCompleted = 0
    @ObservationIgnored private var jobsTotal = 1
    @ObservationIgnored private var didRequestNotificationAuthorization = false
    /// 書き出し中にアプリが裏へ回ったときの通知(継続処理が無いときだけ「戻って」と知らせる)
    @ObservationIgnored private var enterBackgroundObserver: NSObjectProtocol?
    /// 続けて書き出す予定(縦横同時)
    @ObservationIgnored private var queuedJobs: [ExportJob] = []
    /// 状態表示の先頭に付ける「(1/2 横 16:9)」など
    @ObservationIgnored private var jobLabel: String = ""
    /// 「写真アプリにも保存」で保存できなかった出力(縦横同時は 2 本とも入ることがある)。「もう一度写真に保存」で使う
    @ObservationIgnored private var photoSaveFailedURLs: [URL] = []
    /// 写真に保存した動画の localIdentifier(出力ファイルのパス → ID)。TikTok への投稿で使う
    @ObservationIgnored private var photoAssetIDs: [String: String] = [:]

    // 進捗の間引き(任意スレッドから)
    private let progressLock = NSLock()
    @ObservationIgnored private var lastProgressReport: CFAbsoluteTime = 0

    private init() {
        // 前回、書き出し中に終了した(落ちた・強制終了された)ときの作業ファイルを消す。
        // shared を作る前に書き出しが動いていることはないので、まるごと消してよい
        try? FileManager.default.removeItem(at: Self.workDirectoryURL)
        loadHistory()
    }

    // MARK: - Public API

    func start(snapshot: ProjectSnapshot, saveToPhotos: Bool, source: ExportSource? = nil) {
        Analytics.shared.track("export_start", Self.analyticsParams(snapshot, dual: false, saveToPhotos: saveToPhotos)
            .merging(Analytics.shared.exportTiming()) { current, _ in current })
        exportOnMain { [weak self] in
            guard let self, !self.isRunning else { return }
            self.resultSource = source
            self.queuedJobs = []
            self.jobLabel = ""
            self.jobsCompleted = 0
            self.jobsTotal = 1
            self.startOnMain(snapshot: snapshot, saveToPhotos: saveToPhotos)
        }
    }

    /// 横 16:9 → 縦 9:16(作品が 9:16 でなければぼかし背景)の順に 2 本続けて書き出す
    func startDual(snapshot: ProjectSnapshot, saveToPhotos: Bool = false, source: ExportSource? = nil) {
        Analytics.shared.track("export_start", Self.analyticsParams(snapshot, dual: true, saveToPhotos: saveToPhotos)
            .merging(Analytics.shared.exportTiming()) { current, _ in current })
        exportOnMain { [weak self] in
            self?.startDualOnMain(snapshot: snapshot, saveToPhotos: saveToPhotos, source: source)
        }
    }

    /// 音声だけを m4a に書き出す
    func startAudioOnly(snapshot: ProjectSnapshot, source: ExportSource? = nil) {
        exportOnMain { [weak self] in
            self?.startAudioOnlyOnMain(snapshot: snapshot, source: source)
        }
    }

    /// 書き出し画面の結果(完了・失敗・中止)を片付けて待機中に戻す。書き出し中は何もしない。
    /// 別のプロジェクトや、書き出したあとに編集したプロジェクトで書き出し画面を開いたときに呼ぶ
    /// (前の動画を大きな「共有」「TikTok に投稿」で送らせない。前の書き出しは履歴から共有できる)
    func clearResult() {
        exportOnMain { [weak self] in
            guard let self, !self.isRunning else { return }
            self.state = .idle
            self.failureKind = .other
            self.stoppedAfterFirstJob = false
            self.progress = 0
            self.lastOutputURL = nil
            self.lastRunOutputURLs = []
            self.resultSource = nil
            self.savedToPhotos = false
            self.photoSaveError = nil
            self.photoSaveNeedsPermission = false
            self.photoSaveFailedURLs = []
            self.statusText = String(localized: "待機中")
        }
    }

    /// 履歴から削除する(書き出したファイルも削除)
    func deleteRecord(_ record: ExportRecord) {
        exportOnMain { [weak self] in
            guard let self else { return }
            try? FileManager.default.removeItem(at: record.url)
            self.history.removeAll { $0.id == record.id }
            if let last = self.lastOutputURL, last.path == record.url.path {
                self.lastOutputURL = nil
            }
            self.lastRunOutputURLs.removeAll { $0.path == record.url.path }
            // 写真に保存できなかった動画を消したら、保存し直しの案内も片付ける
            if !self.photoSaveFailedURLs.isEmpty {
                self.photoSaveFailedURLs.removeAll { $0.path == record.url.path }
                if self.photoSaveFailedURLs.isEmpty {
                    self.photoSaveError = nil
                    self.photoSaveNeedsPermission = false
                }
            }
            self.saveHistory()
        }
    }

    func cancel() {
        exportOnMain { [weak self] in
            self?.cancelOnMain(dueToBackgroundLimit: false)
        }
    }

    /// onlyLast: 最後の 1 本だけを保存する(TikTok に送るとき)。false なら、縦横同時でできた 2 本とも保存する
    func saveLastOutputToPhotos(onlyLast: Bool = false) async throws {
        // 書き出し時に写真に保存できなかった分があればそれを保存し直す(縦横同時で 1 本だけ失敗したとき、
        // 保存できた方を二重に保存しない)。無ければ今回書き出した動画(縦横同時は 2 本)を保存する
        let urls: [URL] = await MainActor.run {
            let pending = self.photoSaveFailedURLs
            if !pending.isEmpty {
                // 失敗した分だけを保存し直す。失敗した動画がもう消されていたら、保存できた方を二重に保存しないよう何もしない
                let existing = pending.filter { FileManager.default.fileExists(atPath: $0.path) }
                if existing.isEmpty {
                    self.photoSaveFailedURLs = []
                    self.photoSaveError = nil
                    self.photoSaveNeedsPermission = false
                }
                return existing
            }
            if !onlyLast {
                let all = self.lastRunOutputURLs.filter { FileManager.default.fileExists(atPath: $0.path) }
                if !all.isEmpty { return all }
            }
            if let last = self.lastOutputURL, FileManager.default.fileExists(atPath: last.path) { return [last] }
            return []
        }
        guard !urls.isEmpty else {
            throw ExportManagerError.noOutput
        }
        for url in urls {
            let assetID = try await Self.saveVideoToPhotos(url)
            await MainActor.run { self.recordPhotoAsset(assetID, for: url) }
            // 保存できた分は外す(途中で失敗しても、もう一度押したときに同じものを二重に保存しない)
            await MainActor.run { self.photoSaveFailedURLs.removeAll { $0 == url } }
        }
        await MainActor.run {
            // 縦横同時で 1 本だけ保存したとき(TikTok に送る分)は、残りの 1 本をまだ保存していない扱いにする
            // (全体を保存済みにすると、もう 1 本の保存ボタンが消えてしまう)
            var unsaved: [URL] = []
            if onlyLast && !self.savedToPhotos {
                let savedPaths = Set(urls.map { $0.standardizedFileURL.path })
                unsaved = self.lastRunOutputURLs.filter {
                    !savedPaths.contains($0.standardizedFileURL.path) &&
                    self.photoAssetIdentifier(for: $0) == nil &&
                    FileManager.default.fileExists(atPath: $0.path)
                }
            }
            if !unsaved.isEmpty {
                self.photoSaveFailedURLs = unsaved
                self.photoSaveError = nil
                self.photoSaveNeedsPermission = false
                return
            }
            self.photoSaveFailedURLs = []
            self.savedToPhotos = true
            self.photoSaveError = nil
            self.photoSaveNeedsPermission = false
            self.statusText = String(localized: "写真に保存しました")
        }
    }

    // MARK: - Main-thread helpers

    /// メインスレッドで実行(すでにメインなら同期的に実行)
    private func exportOnMain(_ work: @escaping @MainActor () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                work()
            }
        } else {
            Task { @MainActor in
                work()
            }
        }
    }

    /// 始める前に止めた(クリップが無い・空き容量が足りない)
    @MainActor
    private func failBeforeStart(_ message: String, kind: ExportFailureKind) {
        failureKind = kind
        state = .failed(message)
        statusText = message
    }

    @MainActor
    private func startOnMain(snapshot: ProjectSnapshot, saveToPhotos: Bool) {
        guard !isRunning else { return }

        guard !snapshot.isEmpty, snapshot.totalDuration > 0 else {
            let message = String(localized: "書き出すクリップがありません")
            failBeforeStart(message, kind: .noClips)
            return
        }

        // 空き容量チェック(「写真に保存」するときは、写真アプリにできるもう 1 本の分も数える)
        let estimate = StorageEstimator.estimate(for: snapshot, savingToPhotos: saveToPhotos)
        guard estimate.canExport else {
            let message = String(localized: "空き容量が不足しています(必要: \(StorageEstimator.formatBytes(estimate.requiredBytes)) / 空き: \(StorageEstimator.formatBytes(estimate.availableBytes)))")
            failBeforeStart(message, kind: .disk)
            return
        }

        isRunning = true
        state = .preparing
        progress = 0
        savedToPhotos = false
        if jobsCompleted == 0 {
            // 縦横同時の 2 本目では消さない(1 本目で写真に保存できなかったことを最後に伝える)
            photoSaveError = nil
            photoSaveNeedsPermission = false
            photoSaveFailedURLs = []
            lastRunOutputURLs = []
            stoppedAfterFirstJob = false
        }
        lastOutputURL = nil
        statusText = jobLabel + String(localized: "書き出しの準備中…")
        cancelRequested = false
        isSavingToPhotos = false
        runToken += 1
        let token = runToken
        let baseName = outputBaseName()
        expiredInBackground = false
        continuedTaskExpired = false
        currentPipeline = nil
        currentAudioSession = nil
        progressLock.lock()
        lastProgressReport = 0
        progressLock.unlock()

        requestNotificationAuthorizationIfNeeded()
        if saveToPhotos {
            // 許可ダイアログはフォアグラウンドでしか出せないので、先に聞いておく
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { _ in }
        }
        beginBackgroundWork()
        beginContinuedProcessing(title: jobsTotal > 1 ? String(localized: "動画を書き出し中(\(jobsTotal) 本)") : String(localized: "動画を書き出し中"),
                                 wantsGPU: true)

        runTask = Task.detached(priority: .userInitiated) { [weak self] in
            await self?.runExport(snapshot: snapshot, saveToPhotos: saveToPhotos, token: token, baseName: baseName)
        }
    }

    /// 書き出すファイルの名前の先頭(プロジェクトの名前を、ファイル名に使えない文字を除いて使う)。
    /// プロジェクトが分からない・名前が空のときは、これまでと同じ「VideoEditor」
    @MainActor
    private func outputBaseName() -> String {
        guard let id = resultSource?.projectID,
              let name = ProjectLibrary.shared.projects.first(where: { $0.id == id })?.name else {
            return Self.defaultOutputBaseName
        }
        return Self.safeOutputBaseName(name)
    }

    private static let defaultOutputBaseName = "VideoEditor"

    /// ファイル名に使えない文字(/ \ : * ? " < > | と改行など)を「_」にし、先頭の「.」と前後の空白を除く。長い名前は 40 文字まで
    static func safeOutputBaseName(_ name: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.newlines).union(.controlCharacters)
        var cleaned = name.components(separatedBy: invalid).joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        if cleaned.count > 40 { cleaned = String(cleaned.prefix(40)) }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? defaultOutputBaseName : cleaned
    }

    @MainActor
    private func startDualOnMain(snapshot: ProjectSnapshot, saveToPhotos: Bool, source: ExportSource?) {
        guard !isRunning else { return }
        resultSource = source
        guard !snapshot.isEmpty, snapshot.totalDuration > 0 else {
            let message = String(localized: "書き出すクリップがありません")
            failBeforeStart(message, kind: .noClips)
            return
        }
        var landscape = snapshot
        landscape.canvas.aspect = .landscape16x9
        var portrait = snapshot
        portrait.canvas.aspect = .portrait9x16
        // 作品がもともと 9:16 なら収め方(「拡大」など)はそのまま(編集画面と同じ画にする)。
        // ほかの比率から作るときだけ、ぼかし背景で全体を見せる(ExportView.packSnapshot と同じ)
        if snapshot.canvas.aspect != .portrait9x16 {
            portrait.canvas.scaling = .fitBlur
        }
        // モザイクは画面に対する位置で持っているので、向きを変えた 1 本では映像に合わせて置き直す
        // (そのままだと、プレビューで見ない方の 1 本で顔から外れていた)
        landscape.textClips = MosaicRemap.remapped(snapshot.textClips, from: snapshot, to: landscape)
        portrait.textClips = MosaicRemap.remapped(snapshot.textClips, from: snapshot, to: portrait)

        // 空き容量は 2 本分で確認する(作業用マージンは 1 回分)。「写真に保存」するときは、写真アプリにできる 2 本の分も数える
        let first = StorageEstimator.estimate(for: landscape, savingToPhotos: saveToPhotos)
        let second = StorageEstimator.estimate(for: portrait)
        let required = first.requiredBytes + second.estimatedOutputBytes * (saveToPhotos ? 2 : 1)
        guard first.availableBytes >= required else {
            let message = String(localized: "空き容量が不足しています(2 本分で必要: \(StorageEstimator.formatBytes(required)) / 空き: \(StorageEstimator.formatBytes(first.availableBytes)))")
            failBeforeStart(message, kind: .disk)
            return
        }

        queuedJobs = [ExportJob(snapshot: portrait, saveToPhotos: saveToPhotos, label: String(localized: "(2/2 縦 9:16)"))]
        jobLabel = String(localized: "(1/2 横 16:9)")
        jobsCompleted = 0
        jobsTotal = 2
        startOnMain(snapshot: landscape, saveToPhotos: saveToPhotos)
        if !isRunning {
            // 1 本目を始められなかった(容量不足など)
            queuedJobs = []
            jobLabel = ""
        }
    }

    @MainActor
    private func startAudioOnlyOnMain(snapshot: ProjectSnapshot, source: ExportSource?) {
        guard !isRunning else { return }
        resultSource = source
        guard !snapshot.isEmpty, snapshot.totalDuration > 0 else {
            let message = String(localized: "書き出すクリップがありません")
            failBeforeStart(message, kind: .noClips)
            return
        }
        queuedJobs = []
        jobLabel = ""
        jobsCompleted = 0
        jobsTotal = 1
        isRunning = true
        state = .preparing
        progress = 0
        savedToPhotos = false
        photoSaveError = nil
        photoSaveNeedsPermission = false
        photoSaveFailedURLs = []
        lastRunOutputURLs = []
        stoppedAfterFirstJob = false
        lastOutputURL = nil
        statusText = String(localized: "音声の書き出しを準備中…")
        cancelRequested = false
        isSavingToPhotos = false
        runToken += 1
        let token = runToken
        let baseName = outputBaseName()
        expiredInBackground = false
        continuedTaskExpired = false
        currentPipeline = nil
        currentAudioSession = nil
        progressLock.lock()
        lastProgressReport = 0
        progressLock.unlock()

        beginBackgroundWork()
        beginContinuedProcessing(title: String(localized: "音声を書き出し中"), wantsGPU: false)

        runTask = Task.detached(priority: .userInitiated) { [weak self] in
            await self?.runAudioExport(snapshot: snapshot, token: token, baseName: baseName)
        }
    }

    /// この番号の書き出しがまだ続いているか(準備中にキャンセルされて、もう止めたことにしてあれば false)
    @MainActor
    private func isCurrentRun(_ token: Int) -> Bool {
        runToken == token
    }

    /// 書き出した動画を写真に保存し始める(進み具合は 100% のまま、状態の文を変える)
    @MainActor
    private func beginSavingToPhotos() {
        guard isRunning else { return }
        isSavingToPhotos = true
        progress = 1
        statusText = jobLabel + String(localized: "写真に保存しています…")
        if let handle = continuedHandle {
            let overall = Double(jobsCompleted + 1) / Double(max(1, jobsTotal))
            handle.update(completed: overall, subtitle: statusText)
        }
    }

    /// 利用者が「キャンセル」「止める」を押したか(バックグラウンドの時間切れ・システムの停止は含めない)
    @MainActor
    private var userCancelRequested: Bool {
        cancelRequested && !expiredInBackground && !continuedTaskExpired
    }

    @MainActor
    private func cancelOnMain(dueToBackgroundLimit: Bool) {
        guard isRunning else { return }
        if dueToBackgroundLimit {
            expiredInBackground = true
        }
        cancelRequested = true
        queuedJobs = []
        if state == .preparing {
            // 準備中(素材の読み込み・音声効果の処理・声の区間の解析)は、すぐには止まらない所がある。前は終わるまで
            // 「キャンセルしています…」のまま待たせていた。ここですぐに止めたことにして、裏に残った準備の結果は
            // 番号(runToken)が合わないので捨てる。まだ何も書き出していないので、消すファイルは無い
            runTask?.cancel()
            runToken += 1
            finishCancelled(outputURL: nil)
            return
        }
        statusText = String(localized: "キャンセルしています…")
        currentPipeline?.cancel()
        currentAudioSession?.cancelExport()
    }

    // MARK: - Export flow (background)

    /// token: この書き出しの番号(startOnMain が決める)。準備中にキャンセルされると runToken が進むので、
    /// 合わなくなったら結果を捨てる(isCurrentRun)。baseName: ファイル名の先頭(プロジェクトの名前)
    private func runExport(snapshot: ProjectSnapshot, saveToPhotos: Bool, token: Int, baseName: String) async {
        let canvas = snapshot.canvas
        // 書き出し中に使う作業用の場所(tmp/ExportWork)。失敗・キャンセルの後始末はこちらを消す
        let outputURL: URL
        // 検証に通ったあとに移す場所(Documents/Exports)
        let finalURL: URL
        do {
            let urls = try Self.makeOutputURLs(fileExtension: StorageEstimator.fileExtension(for: snapshot),
                                               baseName: baseName)
            outputURL = urls.work
            finalURL = urls.destination
        } catch {
            let message = String(localized: "書き出し先フォルダを作成できませんでした: \(error.localizedDescription)")
            let kind = ExportFailureKind(error: error)
            await MainActor.run {
                guard self.isCurrentRun(token) else { return }
                self.finishFailed(message, outputURL: nil, kind: kind)
            }
            return
        }

        // 字幕を焼き込まない設定なら、書き出し用の構成からだけ字幕を外す(章タイトル・テロップは残る)
        var buildSnapshot = snapshot
        if !canvas.burnInSubtitles {
            buildSnapshot.subtitles = []
        }

        let built: BuiltComposition
        do {
            // 字幕を焼き込まなくても、話している間 BGM を下げる区間には元の字幕を使う
            built = try await CompositionBuilder.build(buildSnapshot, purpose: .export,
                                                       duckingCaptions: canvas.burnInSubtitles ? nil : snapshot.subtitles)
        } catch {
            let message: String
            if let unreadableMessage = Self.unreadableMediaMessage(buildError: error) {
                // どのクリップも読めなかった: 読めない素材として名前を伝える
                message = unreadableMessage
            } else {
                message = String(localized: "映像の構成に失敗しました: \(error.localizedDescription)")
            }
            let kind = ExportFailureKind(error: error)
            await MainActor.run {
                // 準備中にキャンセルして、もう止めたことにしてある(cancelOnMain)なら何もしない
                guard self.isCurrentRun(token) else { return }
                if self.cancelRequested {
                    self.finishCancelled(outputURL: outputURL)
                } else {
                    self.finishFailed(message, outputURL: outputURL, kind: kind)
                }
            }
            return
        }

        // 読めない素材(開いたあとに写真アプリで元の動画を消したなど)があれば、黒い画面・重ねた素材や音の抜けた動画を
        // 「書き出し完了」にしないよう、書き出す前に止める(縦横同時・SNS パックも同じ。残りの 1 本も始めない)
        if let message = Self.unreadableMediaMessage(built.unreadableMedia) {
            await MainActor.run {
                guard self.isCurrentRun(token) else { return }
                if self.cancelRequested {
                    self.finishCancelled(outputURL: outputURL)
                } else {
                    self.finishFailed(message, outputURL: outputURL, kind: .unreadableMedia)
                }
            }
            return
        }

        let pipeline = ExportPipeline(built: built,
                                      outputURL: outputURL,
                                      videoBitrate: StorageEstimator.videoBitrate(for: snapshot),
                                      preferHEVC: StorageEstimator.usesHEVC(for: snapshot),
                                      frameRate: max(1, canvas.frameRate),
                                      audioBitrate: StorageEstimator.audioBitrate(for: snapshot),
                                      fileType: Self.fileType(for: canvas.fileFormat),
                                      // HDR は使わない: 合成(VideoCompositor)が 8bit SDR のため、HLG の印だけ付いた
                                      // SDR の映像になってしまう。本当の HDR 合成ができるまで canvas.preserveHDR は見ない
                                      preserveHDR: false,
                                      onProgress: { [weak self] value in
                                          self?.pipelineReportedProgress(value)
                                      })

        let proceed: Bool = await MainActor.run {
            if !self.isCurrentRun(token) || self.cancelRequested { return false }
            self.currentPipeline = pipeline
            self.state = .exporting
            self.statusText = self.exportingStatusText(percent: 0)
            return true
        }
        guard proceed else {
            await MainActor.run {
                guard self.isCurrentRun(token) else { return }
                self.finishCancelled(outputURL: outputURL)
            }
            return
        }

        let outcome = await pipeline.run()

        switch outcome {
        case .completed:
            let fellBackToSDR = pipeline.didFallBackToSDR

            // 仕上げ(ファイルの書き終わり)の間に「キャンセル」を押していたら、保存しないで止める
            // (時間切れ・システムの停止のときは、できあがった動画を残す)
            let cancelledWhileFinishing: Bool = await MainActor.run { self.userCancelRequested }
            if cancelledWhileFinishing {
                await MainActor.run { self.finishCancelled(outputURL: outputURL) }
                return
            }

            // 書き出したファイルを開き直して検証(長さ・映像トラック)。通らなければ作業ファイルは消す
            if let problem = await Self.verifyOutput(outputURL, expectedDuration: built.duration.seconds) {
                await MainActor.run { self.finishVerificationFailed(problem, outputURL: outputURL) }
                return
            }
            let cancelledWhileVerifying: Bool = await MainActor.run { self.userCancelRequested }
            if cancelledWhileVerifying {
                await MainActor.run { self.finishCancelled(outputURL: outputURL) }
                return
            }

            // 検証に通ったので Exports に移す(以降の写真への保存・履歴は移した先を使う)
            do {
                try Self.moveToExports(outputURL, to: finalURL)
            } catch {
                let message = String(localized: "書き出した動画を保存先に移せませんでした: \(error.localizedDescription)")
                let kind = ExportFailureKind(error: error)
                await MainActor.run { self.finishFailed(message, outputURL: outputURL, kind: kind) }
                return
            }
            // 写真に保存する前にもう一度だけ確かめる(押していたら、移したファイルも消して止める)
            let cancelledBeforePhotos: Bool = await MainActor.run { self.userCancelRequested }
            if cancelledBeforePhotos {
                await MainActor.run { self.finishCancelled(outputURL: finalURL) }
                return
            }

            var saved = false
            var photoError: Error?
            if saveToPhotos {
                // 写真への保存は長い動画だと時間がかかる。「書き出し中… 100%」のまま止まって見えないよう、状態を出す
                await MainActor.run { self.beginSavingToPhotos() }
                do {
                    let assetID = try await Self.saveVideoToPhotos(finalURL)
                    await MainActor.run { self.recordPhotoAsset(assetID, for: finalURL) }
                    saved = true
                } catch {
                    photoError = error
                }
                await MainActor.run { self.isSavingToPhotos = false }
            }
            let savedResult = saved
            let photoErrorResult = photoError
            let durationSeconds = built.duration.seconds
            let description = Self.canvasDescription(for: snapshot, renderSize: built.renderSize)
            await MainActor.run {
                self.finishSucceeded(outputURL: finalURL, saved: savedResult, photoError: photoErrorResult,
                                     fellBackToSDR: fellBackToSDR,
                                     duration: durationSeconds, canvasDescription: description)
            }
        case .cancelled:
            await MainActor.run { self.finishCancelled(outputURL: outputURL) }
        case .failed(let error):
            let message = String(localized: "書き出しに失敗しました: \(error.localizedDescription)")
            let kind = ExportFailureKind(error: error)
            await MainActor.run { self.finishFailed(message, outputURL: outputURL, kind: kind) }
        }
    }

    // MARK: - Audio-only export (background)

    /// token・baseName は runExport と同じ
    private func runAudioExport(snapshot: ProjectSnapshot, token: Int, baseName: String) async {
        // 作業用の場所(tmp/ExportWork)に書き出し、終わったら finalURL(Documents/Exports)に移す
        let outputURL: URL
        let finalURL: URL
        do {
            let urls = try Self.makeOutputURLs(fileExtension: "m4a", baseName: baseName)
            outputURL = urls.work
            finalURL = urls.destination
        } catch {
            let message = String(localized: "書き出し先フォルダを作成できませんでした: \(error.localizedDescription)")
            let kind = ExportFailureKind(error: error)
            await MainActor.run {
                guard self.isCurrentRun(token) else { return }
                self.finishFailed(message, outputURL: nil, kind: kind)
            }
            return
        }

        let built: BuiltComposition
        do {
            // 音声だけの書き出しも、音声効果の処理済みファイルや声の区間ができるのを待ってから作る
            built = try await CompositionBuilder.$waitsForAudioMaterials.withValue(true) {
                try await CompositionBuilder.build(snapshot, purpose: .preview)
            }
        } catch {
            let message: String
            if let unreadableMessage = Self.unreadableMediaMessage(buildError: error) {
                // どのクリップも読めなかった: 読めない素材として名前を伝える
                message = unreadableMessage
            } else {
                message = String(localized: "音声の構成に失敗しました: \(error.localizedDescription)")
            }
            let kind = ExportFailureKind(error: error)
            await MainActor.run {
                guard self.isCurrentRun(token) else { return }
                if self.cancelRequested {
                    self.finishCancelled(outputURL: outputURL)
                } else {
                    self.finishFailed(message, outputURL: outputURL, kind: kind)
                }
            }
            return
        }

        // 音が鳴るはずの素材を読めないときは、音の抜けた音声を「完了」にしないよう、書き出す前に止める
        if let message = Self.unreadableMediaMessage(built.unreadableMedia, audioOnly: true) {
            await MainActor.run {
                guard self.isCurrentRun(token) else { return }
                if self.cancelRequested {
                    self.finishCancelled(outputURL: outputURL)
                } else {
                    self.finishFailed(message, outputURL: outputURL, kind: .unreadableMedia)
                }
            }
            return
        }

        guard let session = AVAssetExportSession(asset: built.composition, presetName: AVAssetExportPresetAppleM4A) else {
            await MainActor.run {
                guard self.isCurrentRun(token) else { return }
                self.finishFailed(String(localized: "音声の書き出しを準備できませんでした"), outputURL: outputURL)
            }
            return
        }
        session.audioMix = built.audioMix
        session.audioTimePitchAlgorithm = .spectral
        let durationSeconds = built.duration.seconds
        if durationSeconds.isFinite && durationSeconds > 0 {
            session.timeRange = CMTimeRange(start: .zero, duration: built.duration)
        }

        let proceed: Bool = await MainActor.run {
            if !self.isCurrentRun(token) || self.cancelRequested { return false }
            self.currentAudioSession = session
            self.state = .exporting
            self.statusText = self.exportingStatusText(percent: 0)
            return true
        }
        guard proceed else {
            await MainActor.run {
                guard self.isCurrentRun(token) else { return }
                self.finishCancelled(outputURL: outputURL)
            }
            return
        }

        // 進捗(0.2 秒ごとに読む)
        let monitor = Task.detached { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 200_000_000)
                if Task.isCancelled { break }
                let value = Double(session.progress)
                self?.pipelineReportedProgress(value)
            }
        }

        do {
            try await session.export(to: outputURL, as: .m4a)
            monitor.cancel()
            await MainActor.run {
                self.currentAudioSession = nil
                if self.cancelRequested {
                    self.finishCancelled(outputURL: outputURL)
                } else {
                    do {
                        // 同じボリューム内の移動なので名前の付け替えだけ(メインでも重くない)
                        try Self.moveToExports(outputURL, to: finalURL)
                        self.finishSucceeded(outputURL: finalURL, saved: false, photoError: nil,
                                             duration: durationSeconds, canvasDescription: String(localized: "音声のみ(m4a)"),
                                             audioOnly: true)
                    } catch {
                        self.finishFailed(String(localized: "音声の書き出しに失敗しました: \(error.localizedDescription)"), outputURL: outputURL,
                                          kind: ExportFailureKind(error: error))
                    }
                }
            }
        } catch {
            monitor.cancel()
            let cancelled = error is CancellationError
            await MainActor.run {
                self.currentAudioSession = nil
                if self.cancelRequested || cancelled {
                    self.finishCancelled(outputURL: outputURL)
                } else {
                    self.finishFailed(String(localized: "音声の書き出しに失敗しました: \(error.localizedDescription)"), outputURL: outputURL,
                                      kind: ExportFailureKind(error: error))
                }
            }
        }
    }

    /// 履歴に表示する出力の説明(例: 「16:9 横 1080p 30fps」)
    private static func canvasDescription(for snapshot: ProjectSnapshot, renderSize: CGSize) -> String {
        let aspect: String
        switch snapshot.canvas.aspect {
        case .original: aspect = String(localized: "元の比率")
        case .portrait9x16: aspect = String(localized: "9:16 縦")
        case .landscape16x9: aspect = String(localized: "16:9 横")
        case .square: aspect = "1:1"
        case .portrait4x5: aspect = String(localized: "4:5 縦")
        case .landscape4x3: aspect = String(localized: "4:3 横")
        case .portrait3x4: aspect = String(localized: "3:4 縦")
        }
        let shortSide = Int(min(renderSize.width, renderSize.height).rounded())
        let codec = StorageEstimator.usesHEVC(for: snapshot) ? "HEVC" : "H.264"
        return "\(aspect) \(shortSide)p \(snapshot.canvas.frameRate)fps \(codec)"
    }

    // MARK: - History

    private static func historyURL() throws -> URL {
        try exportsDirectory().appendingPathComponent("history.json")
    }

    private func loadHistory() {
        guard let url = try? Self.historyURL(),
              let data = try? Data(contentsOf: url) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let records = try? decoder.decode([ExportRecord].self, from: data) else { return }
        history = records.filter { FileManager.default.fileExists(atPath: $0.url.path) }
    }

    private func saveHistory() {
        guard let url = try? Self.historyURL() else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(history) else { return }
        try? data.write(to: url, options: .atomic)
    }

    @MainActor
    private func appendHistory(url: URL, duration: Double, canvasDescription: String) {
        let record = ExportRecord(id: UUID(),
                                  fileName: url.lastPathComponent,
                                  date: Date(),
                                  duration: duration.isFinite ? max(0, duration) : 0,
                                  canvasDescription: canvasDescription,
                                  projectID: resultSource?.projectID)
        var updated = history.filter { $0.fileName != record.fileName && FileManager.default.fileExists(atPath: $0.url.path) }
        updated.insert(record, at: 0)
        if updated.count > Self.historyLimit {
            updated = Array(updated.prefix(Self.historyLimit))
        }
        history = updated
        saveHistory()
    }

    /// 出力ファイルを AVURLAsset で開き、長さ(許容 0.5 秒)と映像トラックの有無を確認する。問題があれば日本語の説明を返す
    private static func verifyOutput(_ url: URL, expectedDuration: Double) async -> String? {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return String(localized: "書き出した動画のファイルが見つかりません")
        }
        let asset = AVURLAsset(url: url)
        do {
            let duration = try await asset.load(.duration)
            let videoTracks = try await asset.loadTracks(withMediaType: .video)
            guard !videoTracks.isEmpty else {
                return String(localized: "書き出した動画に映像トラックがありません")
            }
            let actual = duration.seconds
            guard actual.isFinite else {
                return String(localized: "書き出した動画の長さを読み取れませんでした")
            }
            if expectedDuration.isFinite, expectedDuration > 0, abs(actual - expectedDuration) > 0.5 {
                return String(localized: "書き出した動画の長さが一致しません(出力 \(String(format: "%.1f", actual)) 秒 / 想定 \(String(format: "%.1f", expectedDuration)) 秒)")
            }
            return nil
        } catch {
            return String(localized: "書き出した動画を確認できませんでした: \(error.localizedDescription)")
        }
    }

    private static func fileType(for format: ExportFileFormat) -> AVFileType {
        switch format {
        case .mp4: return .mp4
        case .mov: return .mov
        }
    }

    /// 読めない素材があるときに、失敗として出す文(なければ nil)。件数は部品の数、名前は最初の 1 つ
    /// (同じ素材を分割した切れ端は同じ名前。ほかの名前の素材もあるときは「など」を付ける)。
    /// audioOnly: 音声だけの書き出しでは、音が鳴るはずだった素材だけを数える。GIF の書き出し(GIFExporter)も同じ文を使う
    static func unreadableMediaMessage(_ items: [UnreadableMedia], audioOnly: Bool = false) -> String? {
        let relevant = audioOnly ? items.filter({ $0.affectsAudio }) : items
        let counted = relevant.filter { !$0.isOverLimit && !$0.isEffectFailure }
        // 読めない素材は無く、音声効果だけができなかったとき(元の声のまま書き出さない)
        if counted.isEmpty, let failed = relevant.first(where: { $0.isEffectFailure }) {
            return String(localized: "「\(failed.name)」に音声効果をかけられませんでした。元の声のまま書き出さないように、書き出しを止めました。もう一度書き出してください。続けて止まるときは、iPhone の空き容量を増やすか、その音の「音声効果」で「リセット」を押すと書き出せます。")
        }
        // 読めない素材は無く、同時に重ねた数が多すぎるだけのとき
        if counted.isEmpty, let over = relevant.first {
            return String(localized: "同じ時間に重なっている動画や音が多すぎて、入れられない素材があります(「\(over.name)」)。重ねる動画は同時に \(CompositionBuilder.overlayVideoTrackLimit) 本までにしてから、もう一度書き出してください。")
        }
        guard let name = counted.first?.name else { return nil }
        let count = counted.count
        if counted.contains(where: { $0.name != name }) {
            return String(localized: "読めない素材が \(count) 件あります(「\(name)」など)。編集画面でその素材を置き換えるか削除してから、もう一度書き出してください。")
        }
        return String(localized: "読めない素材が \(count) 件あります(「\(name)」)。編集画面でその素材を置き換えるか削除してから、もう一度書き出してください。")
    }

    /// 合成を作れなかった理由が「どのクリップも読めない」なら、読めない素材の文(それ以外は nil)
    private static func unreadableMediaMessage(buildError error: Error) -> String? {
        guard let builderError = error as? CompositionBuilderError,
              case .unreadableMedia(let items) = builderError else { return nil }
        return unreadableMediaMessage(items)
    }

    // MARK: - Finish (main)

    private static let backgroundLimitMessage = String(localized: "ほかのアプリに切り替えたため止まりました。この画面を開いたまま、もう一度「書き出す」を押してください。")
    private static let sdrFallbackNote = String(localized: "HDRで書き出せなかったためSDRで書き出しました")

    /// 統計に送る書き出しの条件(個人情報は含まない)
    private static func analyticsParams(_ snapshot: ProjectSnapshot, dual: Bool, saveToPhotos: Bool) -> [String: String] {
        let seconds = CompositionBuilder.totalDuration(for: snapshot)
        return [
            "length": Analytics.durationBucket(seconds),
            "clips": String(min(snapshot.clips.count, 99)),
            "aspect": String(describing: snapshot.canvas.aspect),
            "dual": dual ? "1" : "0",
            "photos": saveToPhotos ? "1" : "0",
            "captions": snapshot.subtitles.isEmpty ? "0" : "1",
            "look": String(describing: snapshot.documentary.look),
            "transitions": String(min(snapshot.clips.filter { $0.transition.isActive }.count, 99)),
        ]
    }

    @MainActor
    private func finishSucceeded(outputURL: URL, saved: Bool, photoError: Error?, fellBackToSDR: Bool = false,
                                 duration: Double, canvasDescription: String, audioOnly: Bool = false) {
        let exportedProject = resultSource?.snapshot
        // 企業確認用の動画は、完成した作品の記録(手直しの数・型の学習)には数えない
        let reviewCopy = resultSource?.isReviewCopy == true
        if !audioOnly, !reviewCopy, let source = resultSource, let id = source.projectID {
            CorrectionMeter.finish(id, source.snapshot)
        }

        let usedVideoPattern = VideoPatternHistoryRules.usedPattern(
            exportedProject
        )

        if !audioOnly, !reviewCopy,
        let source = resultSource,
        let projectID = source.projectID,
        usedVideoPattern {
            VideoPatternHistory.record(
                snapshot: source.snapshot,
                projectID: projectID
            )
        }

        Analytics.shared.track("export_done", ["length": Analytics.durationBucket(duration),
                "style": usedVideoPattern ? "1" : "0",
                                               "saved": saved ? "1" : "0",
                                               "sdr_fallback": fellBackToSDR ? "1" : "0",
                                               "audio_only": audioOnly ? "1" : "0"]
            .merging(Analytics.shared.exportTiming()) { current, _ in current })
        currentPipeline = nil
        currentAudioSession = nil
        lastOutputURL = outputURL
        lastRunOutputURLs.append(outputURL)
        // この起動中に書き出したものは「古いものをまとめて削除」や自動削除で消さない
        ExportFileStore.noteExported(outputURL)
        appendHistory(url: outputURL, duration: duration, canvasDescription: canvasDescription)
        // 写真に保存できなかった理由は、縦横同時の 1 本目の分も最後まで残す(結果の画面で知らせる)
        if let photoError {
            photoSaveError = photoError.localizedDescription
            photoSaveNeedsPermission = (photoError as? ExportManagerError) == .photosAccessDenied
            photoSaveFailedURLs.append(outputURL)
        }

        if (cancelRequested || continuedTaskExpired) && jobsCompleted + 1 < jobsTotal {
            // 縦横同時の 1 本目の検証・写真への保存中にキャンセル / 停止された(cancelOnMain が残りを消している)。
            // 書き出せた 1 本目は残し、2 本目は中止したことを伝える
            finishStoppedAfterFirstJob(saved: saved, photoError: photoError, fellBackToSDR: fellBackToSDR)
            return
        }

        if !queuedJobs.isEmpty {
            // 縦横同時: 続けて次の 1 本を書き出す(バックグラウンド処理・継続処理は続行したまま)
            let next = queuedJobs.removeFirst()
            isRunning = false
            jobLabel = next.label
            jobsCompleted += 1
            startOnMain(snapshot: next.snapshot, saveToPhotos: next.saveToPhotos)
            if !isRunning {
                // 次の 1 本を始められなかった(容量不足など)。バックグラウンド処理を終える
                queuedJobs = []
                jobLabel = ""
                endBackgroundWork(success: false)
            }
            return
        }

        // 書き出し 1 回ぶん(縦横同時は最後の 1 本のときだけ)。感想を聞く間隔に使う
        ExportFeedback.noteExportFinished()
        let label = jobLabel
        jobLabel = ""
        progress = 1
        // 縦横同時で 1 本でも写真に保存できなかったら「保存しました」とは言わない
        let savedAll = saved && photoSaveError == nil
        savedToPhotos = savedAll
        state = .finished
        isRunning = false
        let doneText = audioOnly ? String(localized: "音声の書き出し完了") : String(localized: "書き出し完了")
        if let photoSaveError {
            let base = label.isEmpty ? doneText : String(localized: "2 本とも書き出しました")
            statusText = base + String(localized: "(写真への保存に失敗: \(String(photoSaveError)))")
        } else if saved {
            statusText = label.isEmpty ? String(localized: "\(doneText)・写真に保存しました") : String(localized: "2 本とも書き出して写真に保存しました")
        } else {
            statusText = label.isEmpty ? doneText : String(localized: "2 本とも書き出しました")
        }
        if fellBackToSDR {
            statusText += "(\(Self.sdrFallbackNote))"
        }
        if AppLifecycle.shared.isInBackground {
            let body: String
            if photoSaveError != nil {
                body = String(localized: "書き出しは完了しましたが、写真への保存に失敗しました。アプリを開いて保存し直してください")
            } else if savedAll {
                body = String(localized: "動画を書き出して写真に保存しました")
            } else {
                body = audioOnly ? String(localized: "音声の書き出しが完了しました") : String(localized: "動画の書き出しが完了しました")
            }
            Self.postLocalNotification(title: doneText, body: body)
        }
        endBackgroundWork(success: true)
    }

    /// 縦横同時で 1 本目は書き出せたが、その直後にキャンセル / 停止されて 2 本目を始めなかった
    @MainActor
    private func finishStoppedAfterFirstJob(saved: Bool, photoError: Error?, fellBackToSDR: Bool) {
        queuedJobs = []
        jobLabel = ""
        progress = 1
        savedToPhotos = saved && photoSaveError == nil
        stoppedAfterFirstJob = true
        state = .finished
        isRunning = false
        let reason: String
        if continuedTaskExpired {
            reason = String(localized: "ロック画面またはシステムにより停止されたため")
        } else if expiredInBackground {
            reason = String(localized: "バックグラウンドの時間制限のため")
        } else {
            reason = String(localized: "キャンセルしたため")
        }
        var text = saved ? String(localized: "1 本目のみ書き出して写真に保存しました") : String(localized: "1 本目のみ書き出しました")
        text += String(localized: "(\(reason)、2 本目は中止)")
        if let photoError {
            text += String(localized: "(写真への保存に失敗: \(photoError.localizedDescription))")
        }
        if fellBackToSDR {
            text += "(\(Self.sdrFallbackNote))"
        }
        statusText = text
        if (continuedTaskExpired || expiredInBackground) && AppLifecycle.shared.isInBackground {
            Self.postLocalNotification(title: String(localized: "書き出しが停止されました"),
                                       body: String(localized: "1 本目のみ書き出しました。アプリを開いて 2 本目を書き出してください"))
        }
        endBackgroundWork(success: false)
    }

    /// 書き出し自体は終わったが検証に通らなかった。outputURL は作業ファイル(Exports に移す前)なので消す
    @MainActor
    private func finishVerificationFailed(_ message: String, outputURL: URL) {
        currentPipeline = nil
        currentAudioSession = nil
        queuedJobs = []
        jobLabel = ""
        try? FileManager.default.removeItem(at: outputURL)
        isRunning = false
        failureKind = .other
        state = .failed(message)
        statusText = message
        if AppLifecycle.shared.isInBackground {
            Self.postLocalNotification(title: String(localized: "書き出しに問題があります"), body: message)
        }
        endBackgroundWork(success: false)
    }

    @MainActor
    private func finishCancelled(outputURL: URL?) {
        Analytics.shared.track("export_cancelled", ["background_limit": expiredInBackground ? "1" : "0",
                                                    "system_stop": continuedTaskExpired ? "1" : "0"])
        currentPipeline = nil
        currentAudioSession = nil
        queuedJobs = []
        jobLabel = ""
        if let outputURL {
            try? FileManager.default.removeItem(at: outputURL)
        }
        isRunning = false
        if expiredInBackground {
            failureKind = .leftApp
            state = .failed(Self.backgroundLimitMessage)
            statusText = Self.backgroundLimitMessage
            if AppLifecycle.shared.isInBackground {
                Self.postLocalNotification(title: String(localized: "書き出しが中断されました"),
                                           body: String(localized: "アプリを開いたまま再度書き出してください"))
            }
        } else {
            state = .cancelled
            statusText = continuedTaskExpired ? String(localized: "画面をロックしている間に書き出しが止まりました。もう一度「書き出す」を押してください。") : String(localized: "書き出しをキャンセルしました")
            if continuedTaskExpired && AppLifecycle.shared.isInBackground {
                Self.postLocalNotification(title: String(localized: "書き出しが停止されました"),
                                           body: String(localized: "アプリを開いて再度書き出してください"))
            }
        }
        endBackgroundWork(success: false)
    }

    @MainActor
    private func finishFailed(_ message: String, outputURL: URL?, kind: ExportFailureKind = .other) {
        // 失敗の内容は固定の分類だけ送る(メッセージ本文は送らない)
        Analytics.shared.track("export_failed", ["kind": kind.rawValue])
        currentPipeline = nil
        currentAudioSession = nil
        queuedJobs = []
        jobLabel = ""
        if let outputURL {
            try? FileManager.default.removeItem(at: outputURL)
        }
        isRunning = false
        // 「時間制限で中断」と言うのは、本当に時間切れで止めたときだけ(expiredInBackground)。
        // 前は、裏にいる間の失敗をどれも時間制限のせいにしていて、空き容量の不足や読めない素材でも
        // 「アプリを開いたまま再度書き出してください」とだけ出ていた(やり直しても同じ所で失敗する)。
        // 本当の理由を出し、裏で止まったこと(継続処理が無いと GPU が使えない)は、理由が分からないときだけ書き添える
        let continuing = continuedHandle?.isActive ?? false
        let backgroundInterrupted = expiredInBackground
        var finalMessage = backgroundInterrupted ? Self.backgroundLimitMessage : message
        if !backgroundInterrupted, kind == .other, AppLifecycle.shared.isInBackground, !continuing {
            finalMessage += String(localized: "(アプリから離れている間に止まりました。アプリを開いたまま、もう一度書き出してください)")
        }
        failureKind = backgroundInterrupted ? .leftApp : kind
        state = .failed(finalMessage)
        statusText = finalMessage
        if AppLifecycle.shared.isInBackground {
            Self.postLocalNotification(title: String(localized: "書き出しに失敗しました"), body: finalMessage)
        }
        endBackgroundWork(success: false)
    }

    // MARK: - Progress

    /// パイプラインのキューから呼ばれる。UI 更新は 0.15 秒ごとに間引く。
    private func pipelineReportedProgress(_ value: Double) {
        let now = CFAbsoluteTimeGetCurrent()
        progressLock.lock()
        let shouldReport = value >= 1 || now - lastProgressReport >= 0.15
        if shouldReport {
            lastProgressReport = now
        }
        progressLock.unlock()
        guard shouldReport else { return }
        let clamped = min(max(value, 0), 1)
        exportOnMain { [weak self] in
            self?.applyProgress(clamped)
        }
    }

    /// 書き出し中の状態の文(縦横同時は先頭に「(1/2 横 16:9)」が付く)
    @MainActor
    private func exportingStatusText(percent: Int) -> String {
        if currentAudioSession != nil {
            return String(localized: "音声を書き出し中… \(percent)%")
        }
        return jobLabel + String(localized: "書き出し中… \(percent)%")
    }

    @MainActor
    private func applyProgress(_ value: Double) {
        // 写真に保存している間は、遅れて届いた進み具合で「写真に保存しています…」を上書きしない
        guard isRunning, state == .exporting, !cancelRequested, !isSavingToPhotos else { return }
        progress = value
        let percent = Int((value * 100).rounded(.down))
        statusText = exportingStatusText(percent: percent)
        if let handle = continuedHandle {
            // 縦横同時のときは 2 本分を通した進捗にする
            let overall = (Double(jobsCompleted) + value) / Double(max(1, jobsTotal))
            handle.update(completed: overall, subtitle: statusText)
        }
    }

    // MARK: - Background execution

    @MainActor
    private func beginBackgroundWork() {
        if let existing = backgroundTaskID {
            UIApplication.shared.endBackgroundTask(existing)
            backgroundTaskID = nil
        }
        let identifier = UIApplication.shared.beginBackgroundTask(withName: "VideoExport") {
            ExportManager.shared.backgroundTimeExpired()
        }
        backgroundTaskID = (identifier == .invalid) ? nil : identifier
        if enterBackgroundObserver == nil {
            enterBackgroundObserver = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                                                             object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    ExportManager.shared.warnLeavingWithoutContinuedProcessing()
                }
            }
        }
    }

    /// 継続処理(iOS 26+)が動いていないと、裏では約 30 秒で書き出しが止まる。その前に戻るよう知らせる
    @MainActor
    private func warnLeavingWithoutContinuedProcessing() {
        guard isRunning, !cancelRequested else { return }
        guard !(continuedHandle?.isActive ?? false) else { return }
        Self.postLocalNotification(title: String(localized: "書き出しが止まります"),
                                   body: String(localized: "アプリに戻ってください"))
    }

    /// beginBackgroundTask の時間切れ(メインスレッドで呼ばれる)
    private func backgroundTimeExpired() {
        exportOnMain { [weak self] in
            self?.handleBackgroundTimeExpired()
        }
    }

    @MainActor
    private func handleBackgroundTimeExpired() {
        // iOS 26 で継続処理(BGContinuedProcessingTask)が動いていれば書き出しは続けられる。
        // それ以外(iOS 26 未満・継続処理を開始できなかった等)は約 30 秒の猶予しかないため、ここで安全に中断する。
        let continuing = continuedHandle?.isActive ?? false
        if !continuing && isRunning {
            cancelOnMain(dueToBackgroundLimit: true)
        }
        if let id = backgroundTaskID {
            UIApplication.shared.endBackgroundTask(id)
            backgroundTaskID = nil
        }
    }

    @MainActor
    private func endBackgroundWork(success: Bool) {
        if let observer = enterBackgroundObserver {
            NotificationCenter.default.removeObserver(observer)
            enterBackgroundObserver = nil
        }
        if let handle = continuedHandle {
            continuedHandle = nil
            handle.finish(success: success)
        }
        if let id = backgroundTaskID {
            UIApplication.shared.endBackgroundTask(id)
            backgroundTaskID = nil
        }
    }

    /// iOS 26+ の継続処理を始める(ユーザー操作の直後、アプリが前面にある間に呼ばれる)。
    /// 縦横同時の 2 本目は 1 本目の継続処理をそのまま使う(バックグラウンドからは開始できないため)。
    /// 使えないときは何もしない(beginBackgroundTask のフォールバックで続行。理由は ContinuedProcessing.lastDiagnostic)。
    @MainActor
    private func beginContinuedProcessing(title: String, wantsGPU: Bool) {
        guard continuedHandle == nil, jobsCompleted == 0 else { return }
        guard let handle = ContinuedProcessing.begin(kind: .export, title: title,
                                                     subtitle: String(localized: "書き出しの準備中…"), wantsGPU: wantsGPU) else {
            return
        }
        handle.onExpire = { [weak self] in
            self?.continuedProcessingTaskExpired()
        }
        continuedHandle = handle
    }

    /// 継続処理の期限切れ(ロック画面などからのユーザー停止 / システム)→ 書き出しをキャンセル
    private func continuedProcessingTaskExpired() {
        exportOnMain { [weak self] in
            guard let self else { return }
            guard self.isRunning else { return }
            self.continuedTaskExpired = true
            self.cancelOnMain(dueToBackgroundLimit: false)
        }
    }

    // MARK: - Notifications

    /// 書き出しの開始で、通知・写真の許可の確認(システムの表示)が出るかもしれないか。
    /// 全画面広告をその上に重ねないよう、ExportView が書き出し開始の広告を出す前に見る
    static func permissionPromptMayAppear(saveToPhotos: Bool) async -> Bool {
        if saveToPhotos, PHPhotoLibrary.authorizationStatus(for: .addOnly) == .notDetermined {
            return true
        }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        return settings.authorizationStatus == .notDetermined
    }

    @MainActor
    private func requestNotificationAuthorizationIfNeeded() {
        guard !didRequestNotificationAuthorization else { return }
        didRequestNotificationAuthorization = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private static func postLocalNotification(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: "export-\(UUID().uuidString)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }

    // MARK: - Files / Photos

    static func exportsDirectory() throws -> URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let directory = documents.appendingPathComponent("Exports", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// 書き出し中のファイルを置く作業フォルダ(tmp/ExportWork)。Files アプリには出ず、
    /// Documents と同じボリュームなので Exports への移動は名前の付け替えだけで済む
    private static var workDirectoryURL: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("ExportWork", isDirectory: true)
    }

    /// 書き出し中に使う作業ファイル(work)と、検証後に移す Exports のファイル(destination)の場所
    /// baseName: ファイル名の先頭(プロジェクトの名前。safeOutputBaseName を通したもの)。名前は「<先頭>_<日時>.<拡張子>」
    private static func makeOutputURLs(fileExtension: String = "mp4",
                                       baseName: String = "VideoEditor") throws -> (work: URL, destination: URL) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let ext = fileExtension.isEmpty ? "mp4" : fileExtension
        let stamp = formatter.string(from: Date())
        let directory = try exportsDirectory()
        let workDirectory = workDirectoryURL
        try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)
        // 同じ秒のうちに続けて書き出すと(とても短い動画の縦横同時など)名前が重なり、前の動画を上書きしてしまう。
        // そのときは番号を付けて別の名前にする
        let base = baseName.isEmpty ? "VideoEditor" : baseName
        var fileName = "\(base)_\(stamp).\(ext)"
        var number = 2
        while FileManager.default.fileExists(atPath: directory.appendingPathComponent(fileName).path) {
            fileName = "\(base)_\(stamp)_\(number).\(ext)"
            number += 1
        }
        let finalURL = directory.appendingPathComponent(fileName)
        let workURL = workDirectory.appendingPathComponent(fileName)
        if FileManager.default.fileExists(atPath: workURL.path) {
            try FileManager.default.removeItem(at: workURL)
        }
        return (workURL, finalURL)
    }

    /// 作業フォルダで書き出し・検証したファイルを Exports に移す(同じ名前があれば置き換える)
    private static func moveToExports(_ workURL: URL, to finalURL: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: finalURL.path) {
            try fm.removeItem(at: finalURL)
        }
        try fm.moveItem(at: workURL, to: finalURL)
    }

    /// 写真に保存し、保存した動画の localIdentifier を返す(TikTok への投稿で使う。取れなければ nil)
    @discardableResult
    private static func saveVideoToPhotos(_ url: URL) async throws -> String? {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw ExportManagerError.photosAccessDenied
        }
        let holder = PhotoAssetIDHolder()
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            holder.value = request?.placeholderForCreatedAsset?.localIdentifier
        }
        return holder.value
    }

    /// 写真に保存した動画の ID を覚える(メインスレッドで)
    @MainActor
    private func recordPhotoAsset(_ id: String?, for url: URL) {
        guard let id else { return }
        photoAssetIDs[url.standardizedFileURL.path] = id
    }

    /// 書き出した動画を写真に保存したときの localIdentifier(この起動中に保存したものだけ)
    @MainActor
    func photoAssetIdentifier(for url: URL) -> String? {
        photoAssetIDs[url.standardizedFileURL.path]
    }
}

// MARK: - Reader → Writer pipeline

enum ExportPipelineError: LocalizedError {
    case noVideoTrack
    case cannotAddReaderOutput
    case cannotAddWriterInput
    case readerFailed
    case writerFailed
    /// HDR(HLG 10bit)の設定が受け付けられなかった(SDR で再試行する)
    case hdrUnavailable

    var errorDescription: String? {
        switch self {
        case .noVideoTrack: return String(localized: "映像トラックがありません")
        case .cannotAddReaderOutput: return String(localized: "読み込みの設定に失敗しました")
        case .cannotAddWriterInput: return String(localized: "書き出しの設定に失敗しました")
        case .readerFailed: return String(localized: "映像の読み込みに失敗しました")
        case .writerFailed: return String(localized: "ファイルの書き込みに失敗しました")
        case .hdrUnavailable: return String(localized: "HDR(HLG 10bit)では書き出せませんでした")
        }
    }
}

/// 1 トラック分の流し込みの状態。完了の通知はどのスレッドからでも 1 回だけ
/// (キャンセル時は、入力が「受け取れる状態」にならなくても外から終わらせられる)
private final class ExportPumpState {
    private let lock = NSLock()
    private var done = false
    private var completion: (() -> Void)?

    init(completion: @escaping () -> Void) {
        self.completion = completion
    }

    var finished: Bool {
        lock.lock()
        defer { lock.unlock() }
        return done
    }

    /// 初回だけ completion を呼ぶ。呼んだら true
    @discardableResult
    func finishOnce() -> Bool {
        lock.lock()
        if done {
            lock.unlock()
            return false
        }
        done = true
        let handler = completion
        completion = nil
        lock.unlock()
        handler?()
        return true
    }
}

/// 1 回分の書き出し処理(AVAssetReader → AVAssetWriter)
final class ExportPipeline {
    enum Outcome {
        case completed
        case cancelled
        case failed(Error)
    }

    private let built: BuiltComposition
    private let outputURL: URL
    private let videoBitrate: Int
    private let preferHEVC: Bool
    private let frameRate: Int
    private let audioBitrate: Int
    private let fileType: AVFileType
    private let preserveHDR: Bool
    private let onProgress: (Double) -> Void

    private let lock = NSLock()
    private var cancelled = false
    private var activeReader: AVAssetReader?
    /// 流し込み中のトラック(キャンセル時に待たずに終わらせる)
    private var activePumps: [ExportPumpState] = []
    private var fellBackToSDR = false

    private let videoQueue = DispatchQueue(label: "com.personal.videoeditor.export.video", qos: .userInitiated)
    private let audioQueue = DispatchQueue(label: "com.personal.videoeditor.export.audio", qos: .userInitiated)

    init(built: BuiltComposition,
         outputURL: URL,
         videoBitrate: Int,
         preferHEVC: Bool,
         frameRate: Int,
         audioBitrate: Int = StorageEstimator.audioBitrate,
         fileType: AVFileType = .mp4,
         preserveHDR: Bool = false,
         onProgress: @escaping (Double) -> Void) {
        self.built = built
        self.outputURL = outputURL
        self.videoBitrate = videoBitrate
        self.preferHEVC = preferHEVC
        self.frameRate = frameRate
        self.audioBitrate = max(32_000, audioBitrate)
        self.fileType = fileType
        self.preserveHDR = preserveHDR
        self.onProgress = onProgress
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    /// HDR を試みたが受け付けられず、SDR で書き出したか
    var didFallBackToSDR: Bool {
        lock.lock()
        defer { lock.unlock() }
        return fellBackToSDR
    }

    /// どのスレッドからでも呼べる。読み込みを止め、各ループが終了したら writer をキャンセルする。
    func cancel() {
        lock.lock()
        cancelled = true
        let reader = activeReader
        let pumps = activePumps
        lock.unlock()
        reader?.cancelReading()
        // 入力が「次を受け取れる状態」にならないと流し込みのブロックが呼ばれず、キャンセルに気づけない
        // (最後のほうは音声と映像の足並みをそろえる待ちで止まりやすい)。ここで各トラックを終わらせる
        for pump in pumps {
            pump.finishOnce()
        }
    }

    func run() async -> Outcome {
        do {
            if preserveHDR && preferHEVC {
                // HLG 10bit を試す。設定が通らない・途中で失敗した場合は SDR でやり直す
                do {
                    return try await runThrowing(hdr: true)
                } catch {
                    if isCancelled { return .cancelled }
                    lock.lock()
                    fellBackToSDR = true
                    activeReader = nil
                    lock.unlock()
                    try? FileManager.default.removeItem(at: outputURL)
                    onProgress(0)
                }
            }
            return try await runThrowing(hdr: false)
        } catch {
            return isCancelled ? .cancelled : .failed(error)
        }
    }

    // MARK: Settings

    private static var readerAudioSettings: [String: Any] {
        [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
    }

    private var writerAudioSettings: [String: Any] {
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = kAudioChannelLayoutTag_Stereo
        let layoutData = Data(bytes: &layout, count: MemoryLayout<AudioChannelLayout>.size)
        return [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: audioBitrate,
            AVChannelLayoutKey: layoutData
        ]
    }

    /// 映像の出力設定。hdr のときは HEVC Main10 + HLG(BT.2020)の色情報を付ける
    private func videoSettings(hevc: Bool, hdr: Bool) -> [String: Any] {
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: videoBitrate,
            AVVideoExpectedSourceFrameRateKey: frameRate,
            AVVideoMaxKeyFrameIntervalKey: max(1, frameRate * 2)
        ]
        if !hevc {
            compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
        } else if hdr {
            compression[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel as String
        }
        let width = max(2, Int(built.renderSize.width.rounded()))
        let height = max(2, Int(built.renderSize.height.rounded()))
        let codec: AVVideoCodecType = hevc ? .hevc : .h264
        var settings: [String: Any] = [
            AVVideoCodecKey: codec.rawValue,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: compression
        ]
        if hevc && hdr {
            settings[AVVideoColorPropertiesKey] = [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020
            ]
        }
        return settings
    }

    // MARK: Run

    private func runThrowing(hdr: Bool) async throws -> Outcome {
        if isCancelled { return .cancelled }

        let asset: AVAsset = built.composition
        let videoTracks: [AVAssetTrack] = try await asset.loadTracks(withMediaType: .video)
        let audioTracks: [AVAssetTrack] = try await asset.loadTracks(withMediaType: .audio)
        guard !videoTracks.isEmpty else { throw ExportPipelineError.noVideoTrack }

        let durationSeconds = built.duration.seconds
        let validDuration = durationSeconds.isFinite && durationSeconds > 0

        // Writer(HDR の設定が通るかを先に確かめる。ファイルは startWriting まで作られない)
        if FileManager.default.fileExists(atPath: outputURL.path) {
            try? FileManager.default.removeItem(at: outputURL)
        }
        let writer = try AVAssetWriter(outputURL: outputURL, fileType: fileType)
        writer.shouldOptimizeForNetworkUse = true

        var settings = videoSettings(hevc: preferHEVC, hdr: hdr)
        if hdr {
            guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
                throw ExportPipelineError.hdrUnavailable
            }
        } else if preferHEVC && !writer.canApply(outputSettings: settings, forMediaType: .video) {
            settings = videoSettings(hevc: false, hdr: false)
        }
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        videoInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoInput) else {
            throw hdr ? ExportPipelineError.hdrUnavailable : ExportPipelineError.cannotAddWriterInput
        }
        writer.add(videoInput)

        var audioInput: AVAssetWriterInput?
        if !audioTracks.isEmpty {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: writerAudioSettings)
            input.expectsMediaDataInRealTime = false
            guard writer.canAdd(input) else { throw ExportPipelineError.cannotAddWriterInput }
            writer.add(input)
            audioInput = input
        }

        // Reader
        let reader = try AVAssetReader(asset: asset)
        if validDuration {
            reader.timeRange = CMTimeRange(start: .zero, duration: built.duration)
        }

        let readerPixelFormat: OSType = hdr
            ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            : kCVPixelFormatType_32BGRA
        let videoOutput = AVAssetReaderVideoCompositionOutput(
            videoTracks: videoTracks,
            videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: readerPixelFormat])
        videoOutput.videoComposition = built.videoComposition
        videoOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOutput) else {
            throw hdr ? ExportPipelineError.hdrUnavailable : ExportPipelineError.cannotAddReaderOutput
        }
        reader.add(videoOutput)

        var audioOutput: AVAssetReaderAudioMixOutput?
        if audioInput != nil {
            let output = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: Self.readerAudioSettings)
            output.audioMix = built.audioMix
            output.audioTimePitchAlgorithm = .spectral
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { throw ExportPipelineError.cannotAddReaderOutput }
            reader.add(output)
            audioOutput = output
        }

        // Start
        lock.lock()
        if cancelled {
            lock.unlock()
            return .cancelled
        }
        activeReader = reader
        lock.unlock()

        guard reader.startReading() else {
            throw reader.error ?? ExportPipelineError.readerFailed
        }
        guard writer.startWriting() else {
            reader.cancelReading()
            throw writer.error ?? ExportPipelineError.writerFailed
        }
        writer.startSession(atSourceTime: .zero)

        let group = DispatchGroup()
        group.enter()
        pump(input: videoInput, output: videoOutput, reader: reader, writer: writer, queue: videoQueue,
             progressDuration: validDuration ? durationSeconds : nil) {
            group.leave()
        }
        if let audioInput, let audioOutput {
            group.enter()
            pump(input: audioInput, output: audioOutput, reader: reader, writer: writer, queue: audioQueue,
                 progressDuration: nil) {
                group.leave()
            }
        }

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            group.notify(queue: DispatchQueue.global(qos: .userInitiated)) {
                continuation.resume()
            }
        }

        lock.lock()
        activeReader = nil
        activePumps = []
        lock.unlock()

        if isCancelled {
            reader.cancelReading()
            if writer.status == .writing {
                writer.cancelWriting()
            }
            return .cancelled
        }
        if reader.status == .failed {
            if writer.status == .writing {
                writer.cancelWriting()
            }
            throw reader.error ?? ExportPipelineError.readerFailed
        }
        if writer.status == .failed {
            reader.cancelReading()
            throw writer.error ?? ExportPipelineError.writerFailed
        }
        if reader.status == .cancelled || writer.status == .cancelled {
            if writer.status == .writing {
                writer.cancelWriting()
            }
            return .cancelled
        }
        guard writer.status == .writing else {
            throw writer.error ?? ExportPipelineError.writerFailed
        }

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writer.finishWriting {
                continuation.resume()
            }
        }

        if writer.status == .completed {
            onProgress(1)
            return .completed
        }
        if isCancelled { return .cancelled }
        throw writer.error ?? ExportPipelineError.writerFailed
    }

    /// 1 トラック分のサンプルを reader から writer へ流す。終了時に completion を 1 回だけ呼ぶ。
    private func pump(input: AVAssetWriterInput,
                      output: AVAssetReaderOutput,
                      reader: AVAssetReader,
                      writer: AVAssetWriter,
                      queue: DispatchQueue,
                      progressDuration: Double?,
                      completion: @escaping () -> Void) {
        let pumpState = ExportPumpState(completion: completion)
        lock.lock()
        activePumps.append(pumpState)
        let alreadyCancelled = cancelled
        lock.unlock()
        if alreadyCancelled {
            pumpState.finishOnce()
            return
        }
        input.requestMediaDataWhenReady(on: queue) { [weak self] in
            if pumpState.finished { return }

            func finish(markFinished: Bool) {
                if pumpState.finished { return }
                if markFinished && writer.status == .writing {
                    input.markAsFinished()
                }
                pumpState.finishOnce()
            }

            while input.isReadyForMoreMediaData {
                let cancelledNow = self?.isCancelled ?? true
                if cancelledNow || writer.status != .writing {
                    finish(markFinished: false)
                    return
                }
                guard let sample = output.copyNextSampleBuffer() else {
                    // このトラックを読み終えたら入力を閉じる。失敗・キャンセルなら閉じずに終了。
                    // reader.status は全トラックを読み終えるまで .reading のままなので、「.completed のときだけ閉じる」
                    // だと、音声が映像より先に終わる(最後に無音のエンドスクリーンの余白がある等)と音声の入力が閉じられず、
                    // writer が音声を待ち続けて映像も受け取らなくなり、書き出しが途中(音声が終わる位置)で止まっていた
                    let status = reader.status
                    finish(markFinished: status != .failed && status != .cancelled)
                    return
                }
                let time = CMSampleBufferGetPresentationTimeStamp(sample)
                if !input.append(sample) {
                    finish(markFinished: false)
                    return
                }
                if let progressDuration, progressDuration > 0, time.isValid {
                    let seconds = time.seconds
                    if seconds.isFinite {
                        self?.onProgress(min(max(seconds / progressDuration, 0), 1))
                    }
                }
            }
        }
    }
}
