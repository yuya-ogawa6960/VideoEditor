import Foundation

// =====================================================================
// 話していない間の動き(食べる・持ち上げる・見せるなど)が、どこで落ち着くか。
//   - おまかせ編集は、話のあとの話していない間を少しだけ見せる(TalkPlanner.quietScenes)。長さだけで切ると、
//     口に運ぶ途中・持ち上げる途中で終わるので、動きが落ち着く所まで見せる
//   - 動きの大きさは 0.25 秒ごと(HighlightAnalyzer が見どころを探すときに測ったもの。手ぶれは打ち消してある)
//   - ずっと揺れている画では、ふだんの揺れよりはっきり大きい所だけを動きとみなす
// 数字だけの計算なので、例だけで確かめられる(Tests/AutoEdit/QuietActionTests.swift)
// =====================================================================

enum QuietAction {
    /// 測る間隔(秒)。HighlightAnalyzer の 1 マスと同じ
    static let step = 0.25
    /// これより小さい差(輝度 0...255 の平均)は、息づかい・ピントのゆらぎなどで、動きとみなさない
    static let least = 1.5
    /// ふだんの大きさ(小さい方から 4 分の 1 の所)の、この倍より大きければ動き
    static let ratio = 2.0
    /// 動きと動きの間がこれ(秒)までなら、ひと続きの動きとみなす(持ち上げて、口に運んで、かむ。など)
    static let joinGap = 0.75
    /// 動きの前後に残す余白(秒)
    static let margin = 0.25
    /// 1 つの間で見る長さの上限(秒)
    static let longest = 12.0

    /// 動いている所(始まりの順)。values は start から step 秒ごとの動きの大きさ
    static func movingParts(_ values: [Double], start: Double) -> [ClosedRange<Double>] {
        guard values.count >= 4 else { return [] }
        let usual = values.sorted()[(values.count - 1) / 4]
        let threshold = max(least, usual * ratio)
        let bridge = Int((joinGap / step).rounded())
        var parts: [(first: Int, last: Int, count: Int)] = []
        for (i, value) in values.enumerated() where value >= threshold {
            if let last = parts.last, i - last.last <= bridge + 1 {
                parts[parts.count - 1] = (first: last.first, last: i, count: last.count + 1)
            } else {
                parts.append((first: i, last: i, count: 1))
            }
        }
        let end = start + Double(values.count) * step
        // 1 マスだけの跳ね(明るさ・ピントの変化)は動きとみなさない
        return parts.filter { $0.count >= 2 }.map { part in
            let lower = max(start, start + Double(part.first) * step - margin)
            let upper = min(end, start + Double(part.last + 1) * step + margin)
            return lower...max(lower, upper)
        }
    }

    /// t の 1 秒あとまでに始まっている動きが落ち着く所(秒)。動きが無い・limit までに落ち着かないときは nil
    static func settles(after t: Double, by limit: Double, moving: [ClosedRange<Double>]) -> Double? {
        guard let part = moving.first(where: { $0.upperBound > t + 0.3 && $0.lowerBound <= t + 1 }),
              part.upperBound <= limit + 0.001 else { return nil }
        return part.upperBound
    }
}
