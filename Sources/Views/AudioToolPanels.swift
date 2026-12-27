import SwiftUI
import UIKit
import AVFoundation
import Observation

// =====================================================================
// 音声ツールのための下部パネルと進捗表示
//   - EditorNarrationRecordPanel : ナレーションの録音(ルートツールバーの「ナレーション」)
//   - EditorNarrationVolumePanel : ナレーション 1 件の音量
//   - AudioToolProgress / AudioToolProgressOverlay : 無音カット・音量そろえの進捗
// =====================================================================

// MARK: - 進捗

/// 無音カット・音量そろえなど、クリップを順に解析する処理の進み具合
struct AudioToolProgress: Equatable {
    /// 例: 「無音を検出中」
    var title: String
    var done: Int
    var total: Int
}

/// 画面全体を覆う進捗表示(キャンセルつき)
struct AudioToolProgressOverlay: View {
    let progress: AudioToolProgress
    let onCancel: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.5)
                .ignoresSafeArea()
            VStack(spacing: 14) {
                ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
                Text("\(progress.title) \(min(progress.done + 1, max(progress.total, 1)))/\(progress.total)")
                    .font(.callout)
                    .monospacedDigit()
                Button {
                    EditorHaptics.tap()
                    onCancel()
                } label: {
                    Text("キャンセル")
                        .font(VM.Font.label(.subheadline))
                        .foregroundStyle(VM.Palette.ink)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 8)
                        .background(VM.Palette.wash.opacity(0.15), in: VM.pill)
                }
                .buttonStyle(.plain)
            }
            .padding(20)
            .frame(width: 280)
            .background(VM.Palette.floating, in: RoundedRectangle(cornerRadius: VM.Radius.adjusted(14)))
        }
    }
}

// MARK: - 閉じる前に片づける作業

/// 編集画面を閉じる(「一覧」へ戻る)前に片づける音声の作業(メインスレッドでだけ触る)。
/// 閉じたあとにできたナレーションはプロジェクトに保存されないので、ContentView.closeProject が保存の前に見る
enum EditorPendingAudioWork {
    /// 作成中の読み上げの数(0 より大きい間は閉じない)
    static var renderingCount = 0
    /// 録音中のパネルが置く「録音を止めてナレーションを足す」処理(録音していなければ nil)
    static var finishRecording: (() -> Void)?
    /// 開いている音のパネル(✓・一覧へ戻る・書き出しの前に、まだ入れていない値を作品に入れる。✕ なら捨てる)。
    /// 閉じても、「おまかせ」で聞き分けている間は残る
    @MainActor static weak var soundPanel: SoundPanelWork?

    static var isRendering: Bool { renderingCount > 0 }
}

// MARK: - ナレーション録音

struct EditorNarrationRecordPanel: View {
    let project: EditorProject
    let player: PlayerController
    let history: EditorHistory
    /// 録音したナレーションを追加したあとに呼ばれる(選択に使う)
    let onRecorded: (UUID) -> Void

    @State private var recorder = VoiceRecorder()
    /// 録音中にタイムラインを再生する(映像に合わせて話せる)
    @State private var playWhileRecording = false
    /// 録音を始めたときの再生位置(ナレーションの開始位置)
    @State private var playheadAtStart: Double = 0
    @State private var errorMessage: String?
    @State private var resultText: String?
    /// 録音中、イヤホンがないので音を出さずに再生している
    @State private var isMonitorMuted = false
    /// マイクの使用が拒否されている(設定アプリを開くボタンを出す)
    @State private var micDenied = false
    /// 「録音しながら再生」で、録音の頭から切る秒(再生が始まるまでの時間と、AirPods などの出力の遅れ)
    @State private var recordingLeadTrim: Double = 0
    /// 最後に足した録音の開始位置(「録音を聞く」で使う。まだ無ければ nil)
    @State private var lastTakeStart: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                if recorder.isRecording {
                    Label("録音中", systemImage: "record.circle")
                        .font(VM.Font.label(.subheadline))
                        .foregroundStyle(VM.Palette.danger)
                } else {
                    Text("再生位置 \(EditorTimeFormat.short(player.currentTime)) から録音します")
                        .font(.subheadline)
                }
                Spacer()
                Text(MediaTimeText.precise(recorder.isRecording ? recorder.elapsed : 0))
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(recorder.isRecording ? VM.Palette.ink : VM.Palette.textSecondary)
            }

            levelMeter

            HStack {
                Spacer()
                recordButton
                Spacer()
            }

            Toggle("録音しながら再生する", isOn: $playWhileRecording)
                .font(.subheadline)
                .tint(VM.Palette.accent)
                .disabled(recorder.isRecording)
            if playWhileRecording {
                Label(recorder.isRecording && isMonitorMuted
                      ? String(localized: "イヤホンがないため、音を出さずに再生しています")
                      : String(localized: "イヤホンをしているときだけ音が聞こえます(スピーカーの音がマイクに入るのを防ぐため)"),
                      systemImage: "headphones")
                    .font(.caption2)
                    .foregroundStyle(VM.Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(VM.Palette.danger)
                    .fixedSize(horizontal: false, vertical: true)
                if micDenied {
                    // 一度拒否すると許可のダイアログは二度と出ないので、設定アプリへの入り口を出す
                    Button("設定を開く") {
                        openSystemSettings()
                    }
                    .font(VM.Font.label(.caption))
                }
            } else if let resultText {
                Text(resultText)
                    .font(.caption)
                    .foregroundStyle(VM.Palette.textSecondary)
                // 再生位置は録音の終わりへ進めてあるので、いまの録音を聞くにはここから(頭へ戻して再生する)
                if let lastTakeStart, !recorder.isRecording {
                    Button {
                        player.seek(to: lastTakeStart)
                        player.play()
                    } label: {
                        Label("いまの録音を聞く", systemImage: "play.circle")
                            .font(VM.Font.label(.caption))
                    }
                }
            }
        }
        .padding(.top, 6)
        .onChange(of: recorder.headphoneConnected) { _, connected in
            // 録音中にイヤホンをつないだ / 外したら、音を出すかを切り替える(イヤホンのときだけ音を出す)。
            // 外したときは AVPlayer が自分で止まるので、ここで再生し直さない
            guard recorder.isRecording, playWhileRecording else { return }
            isMonitorMuted = !connected
            player.player.isMuted = isMonitorMuted
        }
        .onDisappear {
            // パネルが閉じられたら録音を終えて追加しておく(録音を失わないため)
            if recorder.isRecording {
                finishRecording()
            }
            // 自動ロックの抑止を必ず解除し、中断の通知も外す(録音機とパネルの循環参照を切る)
            IdleTimerGuard.set(false, for: "recording")
            recorder.onInterrupted = nil
            EditorPendingAudioWork.finishRecording = nil
        }
    }

    /// 入力レベルのバー
    private var levelMeter: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(VM.Palette.wash.opacity(0.12))
                Capsule()
                    .fill(recorder.level > 0.85 ? VM.Palette.danger : VM.Palette.success)
                    .frame(width: max(0, geo.size.width * CGFloat(min(max(recorder.level, 0), 1))))
            }
        }
        .frame(height: 8)
        .opacity(recorder.isRecording ? 1 : 0.4)
        .animation(.linear(duration: 0.05), value: recorder.level)
    }

    /// 大きな録音 / 停止ボタン
    private var recordButton: some View {
        Button {
            EditorHaptics.tap()
            toggleRecording()
        } label: {
            ZStack {
                Circle()
                    .stroke(VM.Palette.ink.opacity(0.6), lineWidth: 3)
                    .frame(width: 72, height: 72)
                if recorder.isRecording {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(VM.Palette.danger)
                        .frame(width: 30, height: 30)
                } else {
                    Circle()
                        .fill(VM.Palette.danger)
                        .frame(width: 58, height: 58)
                    Image(systemName: "mic.fill")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(recorder.isRecording ? String(localized: "録音を停止") : String(localized: "録音を開始"))
    }

    // MARK: 操作

    private func toggleRecording() {
        if recorder.isRecording {
            finishRecording()
        } else {
            Task { @MainActor in
                await beginRecording()
            }
        }
    }

    @MainActor
    private func beginRecording() async {
        errorMessage = nil
        resultText = nil
        micDenied = false
        let granted = await recorder.requestPermission()
        guard granted else {
            errorMessage = VoiceRecorderError.permissionDenied.localizedDescription
            micDenied = AVAudioApplication.shared.recordPermission == .denied
            return
        }
        player.pause()
        // 最後まで再生したあとに「録音しながら再生」で録ると、再生は頭から始まるので、開始位置も頭にする
        // (前は作品の終わりに置かれ、プレビューにも書き出しにも入らなかった)
        if playWhileRecording, player.duration > 0, player.currentTime >= player.duration - 0.05 {
            player.seek(to: 0)
        }
        playheadAtStart = max(0, player.currentTime)
        recordingLeadTrim = 0
        // 電話・Siri・エラーなどで録音が止められたら、そこまでをナレーションとして追加する
        recorder.onInterrupted = { url in
            completeRecording(url: url, interrupted: true)
        }
        do {
            try recorder.start()
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        let recordStartedAt = CACurrentMediaTime()
        // 録音中に「一覧」へ戻られたら、閉じる前に止めてナレーションを足す(閉じたあとに足すと保存されない)
        EditorPendingAudioWork.finishRecording = { finishRecording() }
        // 録音中は画面の自動ロックを止める(ロックでアプリが止まると録音も止まるため)
        IdleTimerGuard.set(true, for: "recording")
        if playWhileRecording {
            // イヤホンがないときは音を出さない(スピーカーの音がマイクに入るため)
            isMonitorMuted = !VoiceRecorder.isHeadphoneConnected
            player.player.isMuted = isMonitorMuted
            player.play()
            // 声は聞こえた映像に合わせて入るので、再生が始まるまでの時間と出力の遅れ(AirPods などで約 0.2 秒)の分だけ
            // 録音の頭を切って映像に合わせる
            let lead = (CACurrentMediaTime() - recordStartedAt) + AVAudioSession.sharedInstance().outputLatency
            recordingLeadTrim = lead.isFinite ? min(max(lead, 0), 1.0) : 0
        }
    }

    /// 録音中の再生を止め、音を戻し、録音を始めた位置にバーを戻す
    private func stopPlaybackAndRewind(startedWithPlayback: Bool) {
        if startedWithPlayback { player.pause() }
        player.player.isMuted = false
        isMonitorMuted = false
        player.seek(to: playheadAtStart)
    }

    /// 録音を止めてナレーションとして追加する
    private func finishRecording() {
        completeRecording(url: recorder.stop(), interrupted: false)
    }

    /// 止まった録音をナレーションとして追加する。
    /// interrupted: 電話・Siri・エラーなどでシステム側に止められた(VoiceRecorder が stop() 済みで url を渡してくる)
    private func completeRecording(url: URL?, interrupted: Bool) {
        IdleTimerGuard.set(false, for: "recording")
        EditorPendingAudioWork.finishRecording = nil
        let startedWithPlayback = playWhileRecording
        guard let url else {
            stopPlaybackAndRewind(startedWithPlayback: startedWithPlayback)
            errorMessage = String(localized: "録音ファイルを保存できませんでした。")
            return
        }
        stopPlaybackAndRewind(startedWithPlayback: startedWithPlayback)
        // 長さは保存したファイルから測る(止められた録音機の経過秒は当てにならないため)
        let duration = Self.recordedDuration(of: url, fallback: recorder.elapsed)
        guard duration >= 0.2 else {
            try? FileManager.default.removeItem(at: url)
            errorMessage = interrupted
                ? String(localized: "録音が中断されました。短すぎたため追加しませんでした。")
                : String(localized: "録音が短すぎたため追加しませんでした。")
            return
        }

        history.record(project)
        // 「録音しながら再生」では、出力の遅れなどの分だけ頭を切る(短い録音は 0.2 秒は残す)
        let trim = startedWithPlayback ? min(recordingLeadTrim, max(0, duration - 0.2)) : 0
        var clip = NarrationClip(url: url,
                                 name: MediaStore.displayName(for: url, fallback: String(localized: "ナレーション")),
                                 start: playheadAtStart,
                                 duration: duration - trim)
        clip.sourceStart = trim
        project.narration.append(clip)
        project.sortNarration()
        if interrupted {
            resultText = String(localized: "録音が中断されたため、ここまでを追加しました。")
        } else {
            resultText = String(localized: "\(MediaTimeText.precise(playheadAtStart)) に \(String(format: "%.1f", duration)) 秒のナレーションを追加しました。")
        }
        // 再生位置を録音の終わりへ進める(前は頭へ戻していて、次の録音が同じ所に重なって入っていた)。
        // 聞き直すときは「いまの録音を聞く」で頭から再生する
        lastTakeStart = clip.start
        player.seek(to: clip.end)
        onRecorded(clip.id)
    }

    /// 録音ファイルの長さ(秒)。読めなければ fallback(録音中に測った経過秒)を返す
    private static func recordedDuration(of url: URL, fallback: Double) -> Double {
        guard let file = try? AVAudioFile(forReading: url) else { return fallback }
        let sampleRate = file.processingFormat.sampleRate
        guard sampleRate > 0, file.length > 0 else { return fallback }
        return Double(file.length) / sampleRate
    }

    private func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}

// MARK: - ナレーションの音量

struct EditorNarrationVolumePanel: View {
    @Binding var narration: NarrationClip
    /// 「リセット」で戻す音量。追加した曲(2 曲目以降の BGM)は、足したときの音量(BGM の音量)に戻す
    var resetVolume: Float = 1

    private var gainText: String {
        let db = LoudnessAnalyzer.decibels(fromGain: narration.gain)
        guard db.isFinite else { return "—" }
        if abs(db) < 0.05 { return String(localized: "なし") }
        return db > 0 ? String(localized: "少し大きく") : String(localized: "少し小さく")
    }

    private var hasGain: Bool { abs(narration.gain - 1) > 0.001 }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            EditorSliderRow(title: String(localized: "音量"),
                            value: $narration.volume,
                            range: 0...1,
                            display: "\(Int((narration.volume * 100).rounded()))%")
            HStack {
                Spacer()
                EditorChip(title: String(localized: "リセット"), isSelected: false) {
                    narration.volume = resetVolume
                }
            }

            HStack {
                Text("自動で整えた分: \(gainText)")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(VM.Palette.textSecondary)
                Spacer()
                EditorChip(title: String(localized: "自動調整を取り消す"), isSelected: false) {
                    narration.gain = 1
                }
                .disabled(!hasGain)
                .opacity(hasGain ? 1 : 0.4)
            }

            // 音のフェードイン・フェードアウト(0〜3 秒。AudioFadePanels.swift)
            AudioFadeSliders(fadeIn: $narration.fadeIn, fadeOut: $narration.fadeOut)
        }
        .padding(.top, 6)
    }
}
