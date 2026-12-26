import SwiftUI

// MARK: - 修正した所だけ続けて再生
//
// 修正依頼を反映した直後に、直した所の前後だけを順番に再生して確かめられるようにする。
// 動画を頭から全部見直さなくてよい。
// 見つけられるのは、字幕と画面の文字を変えた所だけ(BGM の音量など、全体にかかる修正は場所が無い)。

enum RevisionSpots {
    struct Spot: Identifiable, Equatable {
        var id: Int
        /// 直した所(出力の秒)
        var time: Double
        var label: String
    }

    /// 直した所の前後、再生する幅
    static let lead = 1.5
    static let tail = 3.0
    /// 一覧に出す数の上限
    static let limit = 20

    /// 修正依頼の反映で作品が変わったか(反映の記録が増えたときだけ)
    static func applied(previous: ProjectSnapshot, current: ProjectSnapshot) -> Bool {
        let before = previous.sponsorBrief?.changesMade ?? []
        let after = current.sponsorBrief?.changesMade ?? []
        guard current.sponsorBrief != nil, !after.isEmpty else { return false }
        return after != before && after.count >= before.count
    }

    /// 反映の前後を比べて、直した所を時刻の順に並べる(近い所は 1 つにまとめる)
    static func spots(previous: ProjectSnapshot, current: ProjectSnapshot) -> [Spot] {
        var found: [(time: Double, label: String)] = []

        for row in JobDiff.rows(old: previous, new: current) {
            guard row.kind == .caption || row.kind == .text || row.kind == .label,
                  let time = row.time else { continue }
            found.append((time, row.title))
        }

        found.sort { $0.time < $1.time }

        var result: [Spot] = []
        for item in found {
            // 前の所の再生幅に入るものは、同じ 1 か所として見る
            if let last = result.last, item.time - last.time <= tail {
                continue
            }
            result.append(Spot(id: result.count, time: item.time, label: item.label))
            if result.count == limit { break }
        }
        return result
    }

    /// 1 か所ぶんの再生する範囲
    static func window(_ spot: Spot, duration: Double) -> ClosedRange<Double> {
        let end = duration > 0 ? min(duration, spot.time + tail) : spot.time + tail
        let start = max(0, min(spot.time - lead, end - 0.5))
        return start...max(start, end)
    }

    enum Step: Equatable {
        /// そのまま再生を続ける
        case stay
        /// 次の所へ移る
        case jump(Int)
        /// 全部見終わった
        case finish
    }

    /// いまの再生位置から、次にすることを決める
    static func step(index: Int, time: Double, spots: [Spot], duration: Double) -> Step {
        guard spots.indices.contains(index) else { return .finish }
        let range = window(spots[index], duration: duration)
        // 作品の終わりまで来たときも、その所は見終わったとする
        let reachedEnd = duration > 0 && time >= duration - 0.05
        guard time >= range.upperBound - 0.02 || reachedEnd else { return .stay }
        return index + 1 < spots.count ? .jump(index + 1) : .finish
    }

    /// ほかの編集のあとも、一覧をそのまま使えるか。
    /// カットや並べ替えで時刻が動いたとき、直した文字をさらに変えたときは、古い時刻を再生しないように空にする。
    static func kept(_ spots: [Spot], previous: ProjectSnapshot, current: ProjectSnapshot) -> [Spot] {
        guard !spots.isEmpty else { return [] }
        let before = previous.clips.map { [$0.id.uuidString, String($0.outputDuration)] }
        let after = current.clips.map { [$0.id.uuidString, String($0.outputDuration)] }
        guard before == after,
              previous.subtitles.map(\.start) == current.subtitles.map(\.start),
              previous.subtitles.map(\.text) == current.subtitles.map(\.text),
              previous.textClips.map(\.start) == current.textClips.map(\.start),
              previous.textClips.map(\.text) == current.textClips.map(\.text) else { return [] }
        return spots
    }
}

// MARK: - 編集画面の上に出す帯

struct RevisionSpotsBanner: View {
    @Binding var spots: [RevisionSpots.Spot]
    let player: PlayerController

    /// 続けて再生しているときの、いま見ている所
    @State private var playing: Int?

    var body: some View {
        if !spots.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Label("修正した \(spots.count) か所", systemImage: "checklist")
                        .font(VM.Font.label(.subheadline))

                    Spacer(minLength: 8)

                    Button {
                        stop()
                        withAnimation { spots = [] }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.footnote.weight(.bold))
                            .frame(width: 32, height: 32)
                    }
                        .accessibilityLabel("閉じる")
                }

                if let playing, spots.indices.contains(playing) {
                    Text(verbatim: "\(playing + 1) / \(spots.count)  \(spots[playing].label)")
                        .font(.caption)
                        .lineLimit(2)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 10) {
                    Button {
                        if playing == nil { start(0) } else { stop() }
                    } label: {
                        Label(playing == nil ? "続けて見る" : "止める",
                              systemImage: playing == nil ? "play.fill" : "pause.fill")
                            .font(VM.Font.label(.subheadline))
                            .foregroundStyle(VM.Palette.onAccentLabel)
                            .frame(maxWidth: .infinity, minHeight: 36)
                    }
                        .buttonStyle(.borderedProminent)

                    if let playing, playing + 1 < spots.count {
                        Button {
                            start(playing + 1)
                        } label: {
                            Label("次へ", systemImage: "forward.end.fill")
                                .font(.subheadline)
                                .frame(minHeight: 36)
                        }
                            .buttonStyle(.bordered)
                    }
                }

                Text("字幕と画面の文字を直した所の前後だけを順に再生します。BGM など全体の修正は、通して見て確かめてください。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
                .padding(12)
                .background(VM.Palette.floating, in: RoundedRectangle(cornerRadius: VM.Radius.adjusted(14)))
                .padding(.horizontal, 12)
                // 上のバー(閉じる・書き出し)には重ねない
                .padding(.top, 60)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .transition(.move(edge: .top).combined(with: .opacity))
                .onChange(of: player.currentTime) { _, time in
                    advance(time)
                }
                .onChange(of: player.isPlaying) { _, isPlaying in
                    // 自分で止めたときは、続けて見るのもやめる
                    if !isPlaying { playing = nil }
                }
                .onDisappear { playing = nil }
        }
    }

    private func start(_ index: Int) {
        guard spots.indices.contains(index) else { return }
        if playing == nil, index == 0 {
            Analytics.shared.track("revision_replay", ["spots": spots.count > 3 ? "many" : "few"])
        }
        let range = RevisionSpots.window(spots[index], duration: player.duration)
        player.seek(to: range.lowerBound)
        player.play()
        playing = index
    }

    private func stop() {
        guard playing != nil else { return }
        playing = nil
        player.pause()
    }

    private func advance(_ time: Double) {
        guard let playing else { return }
        switch RevisionSpots.step(index: playing, time: time, spots: spots, duration: player.duration) {
        case .stay:
            break
        case .jump(let next):
            start(next)
        case .finish:
            self.playing = nil
            player.pause()
        }
    }
}
