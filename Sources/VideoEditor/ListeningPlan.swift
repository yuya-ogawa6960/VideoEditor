import Foundation

// =====================================================================
// 文字起こしで、一度に聞く範囲の決め方(純粋関数。Foundation だけに依存)。
//
// 1.12.139 までは、細かく切った動画を、切れ端 1 つずつ、切った所ちょうどで音にして聞かせていた。数秒の切れ端では、
// 始まりと終わりの言葉が途中で切れ、前後に何を話しているかも分からないので、聞き間違いや抜けが増えていた。
// 今は、同じ素材の近い切れ端をまとめ、前後の音も少し足して 1 回で聞く。字幕には、動画に残した所の言葉だけを使う。
// クラウドは聞かせた長さでポイントが決まるので、ここは使わない(切れ端だけを送る)。
// 古い読み方(SFSpeechRecognizer)で 50 秒ごとに分ける所も、前後を少し重ねて聞き、言葉が切れないようにする
// =====================================================================

enum ListeningPlan {
    /// 前後に足して聞く長さ(秒)
    static let margin: Double = 1.5
    /// 切れ端の間がこれより短ければ、間の音も入れて 1 回で聞く(秒)
    static let joinGap: Double = 5
    /// まとめて聞く長さの上限(秒)。これより長い 1 つのクリップは、そのまま 1 回で聞く
    static let longestGroup: Double = 1_200
    /// 分けて聞くとき、境目の前後に重ねる長さ(秒)
    static let overlap: Double = 1

    /// 聞く相手(元素材の秒)。source が同じもの(同じ素材・同じ言語)だけをまとめる
    struct Piece {
        var source: String
        var start: Double
        var end: Double
        /// 素材の長さ(分かるときだけ。終わりに足す音が素材をはみ出さないように)
        var sourceLength: Double? = nil
    }

    /// 1 回で聞く範囲
    struct Group: Equatable {
        /// この範囲に入る Piece の番号
        var members: [Int]
        var start: Double
        var end: Double
    }

    /// 近い切れ端をまとめる。どの Piece も、ちょうど 1 つの Group に入る
    static func groups(_ pieces: [Piece]) -> [Group] {
        var result: [Group] = []
        var bySource: [String: [Int]] = [:]
        for (index, piece) in pieces.enumerated() { bySource[piece.source, default: []].append(index) }
        for source in bySource.keys.sorted() {
            let order = bySource[source, default: []].sorted {
                (pieces[$0].start, pieces[$0].end, $0) < (pieces[$1].start, pieces[$1].end, $1)
            }
            var current: Group? = nil
            for index in order {
                let piece = pieces[index]
                if var group = current, piece.start - group.end <= joinGap,
                   max(group.end, piece.end) - group.start <= longestGroup || piece.end <= group.end {
                    group.members.append(index)
                    group.end = max(group.end, piece.end)
                    current = group
                } else {
                    if let current { result.append(current) }
                    current = Group(members: [index], start: piece.start, end: piece.end)
                }
            }
            if let current { result.append(current) }
        }
        return result.map { group in
            var wide = group
            let length = group.members.compactMap { pieces[$0].sourceLength }.max()
            wide.start = max(0, min(group.start, group.start - margin))
            wide.end = max(group.end, min(group.end + margin, length ?? .infinity))
            return wide
        }
    }

    /// 広く聞いた言葉のうち、start〜end(元素材の秒)で話しているもの。言葉の真ん中がこの中にあれば使い、はみ出した時刻は縁にそろえる。
    /// 長いひとかたまりで届いた言葉が縁にかかるときは、文字ごとに分けて、中にある文字だけを使う
    static func words(_ tokens: [TimedToken], from start: Double, to end: Double) -> [TimedToken] {
        guard end > start else { return [] }
        return tokens.compactMap { token in
            guard token.end > start - 0.001, token.start < end else { return nil }
            var kept = token
            let isOnEdge = token.start < start - 0.05 || token.end > end + 0.05
            let letters = Array(token.text)
            if isOnEdge, letters.count >= 4, token.end - token.start > 1 {
                let length = token.end - token.start
                func middle(_ k: Int) -> Double { token.start + length * (Double(k) + 0.5) / Double(letters.count) }
                let inside = letters.indices.filter { middle($0) >= start && middle($0) < end }
                guard let first = inside.first, let last = inside.last else { return nil }
                kept.text = String(letters[first...last])
                kept.start = token.start + length * Double(first) / Double(letters.count)
                kept.end = token.start + length * Double(last + 1) / Double(letters.count)
                guard !kept.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            } else {
                let middle = (token.start + token.end) / 2
                guard middle >= start, middle < end else { return nil }
            }
            kept.start = min(max(kept.start, start), end)
            kept.end = min(max(kept.end, kept.start), end)
            return kept
        }
    }

    /// 分けて聞いた結果をつなぐ。parts は、境目の前後を重ねて聞いた言葉(時刻順)で、core はそれぞれが受け持つ範囲。
    /// 境目の言葉は両方に入っていることがあるので、前の部分のものを残し、それと重なる後ろの言葉を外す。
    /// 境目のすぐ後ろで、前の部分だけが聞き取れた言葉は、それを使う
    static func joined(_ parts: [(core: ClosedRange<Double>, words: [TimedToken])]) -> [TimedToken] {
        var result: [TimedToken] = []
        for (index, part) in parts.enumerated() {
            let isFirst = index == 0
            let isLast = index == parts.count - 1
            // 2 回の聞き取りで時刻が少しずれても抜けないよう、受け持ちの範囲を 0.15 秒ずつ広く取る
            let lower = isFirst ? -Double.infinity : part.core.lowerBound - 0.15
            let upper = isLast ? Double.infinity : part.core.upperBound + 0.15
            var mine = part.words.filter {
                let middle = ($0.start + $0.end) / 2
                return middle >= lower && middle < upper
            }
            if !isFirst {
                let border = parts[index - 1].core.upperBound
                let spare = parts[index - 1].words.filter { word in
                    let middle = (word.start + word.end) / 2
                    guard middle >= border + 0.15, middle < border + 0.6 else { return false }
                    return !mine.contains { other in
                        (other.start < word.end + 0.05 && other.end > word.start - 0.05)
                            || (other.text == word.text && abs(other.start - word.start) < 0.5)
                    }
                }
                if !spare.isEmpty { mine = (mine + spare).sorted { $0.start < $1.start } }
            }
            let before = result.last?.end ?? -Double.infinity
            for word in mine {
                let length = word.end - word.start
                let shared = min(word.end, before) - word.start
                if word.start < before, shared >= max(0.02, length * 0.5) { continue }
                var kept = word
                kept.start = max(word.start, min(before, word.end))
                result.append(kept)
            }
        }
        return result
    }
}
