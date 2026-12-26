import SwiftUI

// MARK: - 案件の「使わない言葉」の早めの警告
//
// 書き出しの直前に「案件チェック」で気づくのでは遅いので、
// 字幕を作った・文字を入れた直後に、使わない約束の言葉が入ったことを知らせる。
// 探し方は「案件チェック」と同じ(SponsorCheck.avoidHits)。
// 直すかどうかは利用者が決める。勝手に消したり書き換えたりしない。

enum JobWordWatch {
    struct Hit: Identifiable, Equatable {
        var word: String
        /// 最初に見つかった所(出力の秒)
        var time: Double
        var id: String { word }
    }

    /// 文字に関わる所が変わったか(変わっていなければ探さない。編集のたびに呼ばれるので軽くする)
    static func textChanged(_ a: ProjectSnapshot, _ b: ProjectSnapshot) -> Bool {
        a.subtitles != b.subtitles ||
        a.textClips != b.textClips ||
        a.lowerThirds != b.lowerThirds ||
        a.titleCards != b.titleCards ||
        a.sponsorBrief?.avoid != b.sponsorBrief?.avoid ||
        a.canvas.burnInSubtitles != b.canvas.burnInSubtitles
    }

    /// いま入っている「使わない言葉」
    static func hits(_ snapshot: ProjectSnapshot) -> [Hit] {
        guard let brief = snapshot.sponsorBrief else { return [] }
        return SponsorCheck.avoidHits(brief, snapshot: snapshot)
            .map { Hit(word: $0.word, time: $0.time) }
    }

    /// 編集のたびに呼ぶ。出している警告の一覧を返す。
    /// - 直前には無かった言葉が入ったら、警告に足す
    /// - 直して無くなった言葉は、警告から外す
    /// - 作品を開いた直後(直前が空)は、警告しない(開くたびに出さない)
    static func next(
        _ shown: [Hit],
        previous: ProjectSnapshot,
        current: ProjectSnapshot
    ) -> [Hit] {
        guard let brief = current.sponsorBrief, !brief.avoid.isEmpty else { return [] }
        guard textChanged(previous, current) else { return shown }

        let now = hits(current)
        let nowByWord = Dictionary(now.map { ($0.word, $0) }, uniquingKeysWith: { a, _ in a })

        // 出している警告は、まだ入っているものだけ残す(秒は新しい位置にする)
        var result = shown.compactMap { nowByWord[$0.word] }

        guard !previous.clips.isEmpty else { return result }

        // 直前には警告の対象でなかった言葉だけを足す。
        // 字幕を作った・文字を入れたときと、約束を足したらもう入っていたときの両方で知らせる。
        let old = Set(hits(previous).map(\.word))
        let listed = Set(result.map(\.word))

        for hit in now where !old.contains(hit.word) && !listed.contains(hit.word) {
            result.append(hit)
        }

        return result
    }
}

// MARK: - 編集画面の上に出す帯

struct JobWordBanner: View {
    @Binding var hits: [JobWordWatch.Hit]
    /// その秒へ移る
    let onSeek: (Double) -> Void

    private var shown: [JobWordWatch.Hit] { Array(hits.prefix(3)) }

    var body: some View {
        if !hits.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Label("案件で使わない言葉が入っています", systemImage: "exclamationmark.triangle.fill")
                        .font(VM.Font.label(.subheadline))
                        .foregroundStyle(VM.skin == .standard ? Color.yellow : VM.Palette.warning)
                        // 英語などの長い文は、切らずに折り返す
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 8)

                    Button {
                        withAnimation { hits = [] }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.footnote.weight(.bold))
                            .frame(width: 32, height: 32)
                    }
                        .accessibilityLabel("閉じる")
                }

                ForEach(shown) { hit in
                    Button {
                        onSeek(hit.time)
                    } label: {
                        HStack(spacing: 8) {
                            Text(verbatim: "「\(hit.word)」")
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            Text(verbatim: SponsorCheck.clock(hit.time))
                                .monospacedDigit()
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                        }
                            .font(.subheadline)
                            .frame(minHeight: 32)
                            .contentShape(Rectangle())
                    }
                        .buttonStyle(.plain)
                        .accessibilityHint("その場面へ移動")
                }

                if hits.count > shown.count {
                    Text("ほか \(hits.count - shown.count) 件")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Text("直すと自動で消えます。書き出しの前に「案件チェック」でも確かめられます。")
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
                .onAppear {
                    Analytics.shared.track("job_word_warning")
                }
        }
    }
}
