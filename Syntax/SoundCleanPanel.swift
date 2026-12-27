import SwiftUI
import AVFoundation

// 「音をきれいに」: 残したい音を選ぶだけ。強さは、選んだあとに動かせる

struct SoundCleanSection: View {
    let work: SoundPanelWork
    /// おまかせ: 音を聞き分けて選ぶ。戻り値: 選んだ種類(選べなかったら nil)
    let choose: () async -> SoundCleanup.Kind?

    var body: some View {
        let shown = work.draft.shownCleanup
        VStack(alignment: .leading, spacing: 14) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    EditorChip(title: String(localized: "なし"), isSelected: shown == nil && !work.isListening) { work.pick(nil) }
                    EditorChip(title: String(localized: "おまかせ"), isSelected: work.isListening) { work.listen(choose) }
                        .overlay(alignment: .trailing) {
                            if work.isListening {
                                ProgressView()
                                    .controlSize(.mini)
                                    .tint(VM.Palette.onAccent)
                                    .padding(.trailing, 3)
                            }
                        }
                    ForEach(SoundCleanup.Kind.allCases) { kind in
                        EditorChip(title: kind.displayName, isSelected: shown?.kind == kind && !work.isListening) { work.pick(kind) }
                    }
                }
            }
            if let shown {
                EditorSliderRow(title: String(localized: "雑音を消す"), value: amount(\.noise, shown), range: 0...1,
                                display: percent(shown.noise))
                if shown.kind != .scene {
                    EditorSliderRow(title: String(localized: "音をととのえる"), value: amount(\.finish, shown), range: 0...1,
                                    display: percent(shown.finish))
                }
                if shown.kind == .music {
                    EditorSliderRow(title: String(localized: "ひびき"), value: amount(\.space, shown), range: 0...1,
                                    display: percent(shown.space))
                }
            }
        }
    }

    private func percent(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }

    private func amount(_ path: WritableKeyPath<SoundCleanup, Double>, _ shown: SoundCleanup) -> Binding<Double> {
        Binding(get: { (work.draft.shownCleanup ?? shown)[keyPath: path] }, set: { value in
            var cleanup = work.draft.shownCleanup ?? shown
            cleanup[keyPath: path] = value
            var next = work.draft
            next.clean(cleanup)
            work.change(to: next)
        })
    }
}

/// 「比較」を押している間だけ、元の音を鳴らす(映像はそのまま進む)
@MainActor
final class SoundCompare {
    private var original: AVPlayer?
    /// 音を消したプレビュー(押している間にプレイヤーが作り直されても、いまのプレイヤーの音を戻す)
    private weak var muted: PlayerController?

    /// from: いまの再生位置に当たる、元の素材の秒。to: クリップの終わり
    func start(_ player: PlayerController, url: URL, from: Double, to: Double, speed: Double, volume: Double) {
        stop()
        let other = AVPlayer(url: url)
        other.volume = Float(min(max(volume, 0), 1))
        other.currentItem?.audioTimePitchAlgorithm = .spectral
        other.currentItem?.forwardPlaybackEndTime = CMTime(seconds: max(from, to), preferredTimescale: 48_000)
        other.seek(to: CMTime(seconds: max(0, from), preferredTimescale: 48_000), toleranceBefore: .zero, toleranceAfter: .zero)
        original = other
        // 録音中など、もう音を消しているときは、離しても消えたままにする
        if !player.player.isMuted {
            player.player.isMuted = true
            muted = player
        }
        if !player.isPlaying { player.play() }
        other.playImmediately(atRate: Float(min(max(speed, 0.25), 4)))
    }

    func stop() {
        original?.pause()
        original = nil
        muted?.player.isMuted = false
        muted = nil
    }
}
