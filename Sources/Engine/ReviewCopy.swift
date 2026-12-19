import SwiftUI

// MARK: - 企業確認用の動画
//
// 企業に確認してもらうための動画。右上に「第 2 稿 確認用 0:12」のように、稿の番号と時刻を入れる。
// 相手が「0:12 の所を直してください」と時刻で伝えられるようにするため。
// 作品そのものは変えない(書き出すときだけ、時刻の文字を足した写しを使う)。
// 納品する動画には使わない(通常の「書き出す」を使う)。

enum ReviewCopy {
    /// 時刻の文字を足す数の上限(長い動画は、時刻の刻みを粗くする)
    static let maxStamps = 600

    /// 時刻を何秒おきに変えるか
    static func step(duration: Double) -> Int {
        guard duration.isFinite, duration > 0 else { return 1 }
        return max(1, Int((duration / Double(maxStamps)).rounded(.up)))
    }

    static func label(number: Int, time: Double) -> String {
        String(localized: "第\(number)稿 確認用") + " " + SponsorCheck.clock(time)
    }

    /// 時刻入りの文字(作品の長さぶん)
    static func stamps(number: Int, duration: Double) -> [TextClip] {
        guard duration.isFinite, duration > 0 else { return [] }

        var style = TextStyle()
        style.sizeRatio = 0.035
        style.backgroundColorHex = "#000000"
        style.backgroundOpacity = 0.6

        let step = step(duration: duration)
        var result: [TextClip] = []
        var second = 0

        while Double(second) < duration {
            let length = min(Double(step), duration - Double(second))
            var clip = TextClip(
                text: label(number: number, time: Double(second)),
                start: Double(second),
                duration: length
            )
            clip.style = style
            clip.widthRatio = 0.6
            clip.center = NormalizedPoint(x: 0.75, y: 0.06)
            clip.edgeAnchor = .topRight
            result.append(clip)
            second += step
        }

        return result
    }

    /// 確認用に書き出す写し。作品が空のときは nil。
    /// 画質は送りやすい軽さ(720p まで)にし、字幕は必ず映像に入れる。
    static func snapshot(_ source: ProjectSnapshot, number: Int) -> ProjectSnapshot? {
        let duration = CompositionBuilder.playbackDuration(for: source)
        guard !source.clips.isEmpty, duration > 0 else { return nil }

        var copy = source
        copy.textClips += stamps(number: max(1, number), duration: duration)
        copy.canvas.resolution = source.canvas.resolution.capped(at: .hd720)
        copy.canvas.quality = .standard
        copy.canvas.bitrateMbps = nil
        copy.canvas.burnInSubtitles = true
        return copy
    }
}

// MARK: - 書き出し画面に出す行

struct ReviewCopySection: View {
    let number: Int
    let disabled: Bool
    let onStart: () -> Void

    var body: some View {
        Section {
            Button {
                EditorHaptics.tap()
                onStart()
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("企業確認用の動画を書き出す")
                            .font(.subheadline.weight(.semibold))
                        Text("第\(number)稿・時刻入り・軽い画質")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "clock.badge.checkmark")
                }
                    .frame(minHeight: 44, alignment: .leading)
            }
                .disabled(disabled)
        } footer: {
            Text("右上に稿の番号と時刻が入ります。相手が直してほしい所を時刻で伝えられます。納品には、下の「書き出す」で作った動画を使ってください。")
        }
    }
}
