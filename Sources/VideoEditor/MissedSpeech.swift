import Foundation

// =====================================================================
// 話し声が入っているのに、字幕が無い所(字幕の一覧の「字幕の抜けを探す」)。
//
// 音声認識は、周りの音が大きい所・小さな声・早口で、言葉を 1 つも返さないことがある。前は「字幕ができました」とだけ
// 知らせていたので、抜けた所は動画を全部見直さないと分からなかった。
// 端末の中の音の分類(HighlightAnalyzer.talkingRuns)で話し声と分かった所を、いまある字幕と比べて、場所を見せる。
//   - 自動では聞き直さない(同じ音を同じ方法で聞いても、変わらないことが多い)。聞いて、書き足してもらう
//   - 周りの人の声のこともあるので、字幕を勝手に足さない
// =====================================================================

enum MissedSpeech {
    typealias Span = (start: Double, end: Double)

    /// 字幕の無い所(出来上がりの動画の秒)
    struct Spot: Identifiable, Equatable {
        let start: Double
        let end: Double
        var id: Double { start }
    }

    /// これより短い所は出さない(息・短い返事・字幕から外した「えーと」)
    static let shortest = 1.0
    /// 字幕の前後のこの長さは、字幕があるとみる(音の分類は 1 秒ごとなので、声の端は少しはみ出す)
    static let margin = 0.5
    /// 声と声の間がこれより短ければ、1 つの話とみる
    static let joinGap = 0.7
    /// 1 度に見せる数
    static let most = 20

    /// voices: 話し声の入っている所。captions: いまある字幕(どちらも出来上がりの動画の秒。順番はばらばらでよい)
    static func spots(voices: [Span], captions: [Span]) -> [Spot] {
        let covered = merged(captions.map { (start: $0.start - margin, end: $0.end + margin) }, gap: 0)
        var result: [Spot] = []
        func add(_ start: Double, _ end: Double) {
            if end - start >= shortest { result.append(Spot(start: start, end: end)) }
        }
        for voice in merged(voices, gap: joinGap) {
            var from = voice.start
            for caption in covered where caption.end > from && caption.start < voice.end {
                add(from, caption.start)
                from = max(from, caption.end)
            }
            add(from, voice.end)
        }
        return result
    }

    /// 重なる区間・間が gap までの区間をつなぐ(始まりの順)
    static func merged(_ spans: [Span], gap: Double) -> [Span] {
        var result: [Span] = []
        for span in spans.filter({ $0.end > $0.start }).sorted(by: { $0.start < $1.start }) {
            if let last = result.last, span.start <= last.end + gap {
                result[result.count - 1].end = max(last.end, span.end)
            } else {
                result.append(span)
            }
        }
        return result
    }

    /// 両方に入っている所(はっきり話し声と分かった所を、音の鳴っている所だけにする)
    static func overlap(_ a: [ClosedRange<Double>], _ b: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        var result: [ClosedRange<Double>] = []
        for one in a {
            for other in b where other.upperBound > one.lowerBound && other.lowerBound < one.upperBound {
                result.append(max(one.lowerBound, other.lowerBound)...min(one.upperBound, other.upperBound))
            }
        }
        return result.sorted { $0.lowerBound < $1.lowerBound }
    }
}
