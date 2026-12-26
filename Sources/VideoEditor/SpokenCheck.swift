import Foundation

// =====================================================================
// できあがりの話を、つなげて聞き直す(おまかせ編集の最後の確認)。
//   - 言い直しは、素材の上で先に探してある(SpokenTidy.find)。ただ、長い間(2.5 秒より長い)をあけて話し直した所は、
//     素材の上では別の話とみなす。その間を編集で詰めると、できあがりでは同じ出だしが 2 回続けて聞こえる。
//     ここでは、詰めたあとの並びで探す
//   - つなげて聞くのは、同じ素材を順に使っている切れ端だけ。ほかの場面をはさんだ所・つなぎで音が重なる所はまたがない
//   - 話し直すまでの間に 1.2 秒より長い場面(食べている所など)を残してあるときは、切らない
//   - 1 回だけ探す(外したあとに、また探して縮めることはしない)
//   - 決めきれない所(doubts)は切らずに返す。結果の画面で「外す」「そのまま」を選んでもらう
// 時刻はすべてできあがりの秒。すべて端末の中で、言葉はどこにも送らない。例文だけで確かめられる(SpokenCheckTests.swift)
// =====================================================================

enum SpokenCheck {
    /// 前の回のあと、話し直すまでの間(秒)。できあがりでこれより長くあいていれば、間の場面が大事とみて切らない
    static let longestPause = 1.2
    /// 話の前後に残す余白(秒)。TalkCleanup.speechPad と同じ
    static let pad = 0.15

    /// できあがりの切れ端 1 つ
    struct Part: Equatable {
        var start: Double
        var end: Double
        /// 頭と終わりの、つなぎで前後と重なっていて切れない長さ(秒)
        var headRoom = 0.0
        var tailRoom = 0.0
        /// 読んだ言葉と、音のない所
        var words: [TimedToken] = []
        var quiet: [ClosedRange<Double>] = []
        /// 次の切れ端が同じ素材の続きで、音も重ならない(ひと続きの話として聞こえる)
        var continues = false
    }

    /// 言い直しの前の回とみる所(切る範囲。始まりの順)。cuts: 話の整理で詰めることに決めた所
    static func retakes(parts: [Part], cuts: [(start: Double, end: Double)], level: Int) -> [(start: Double, end: Double)] {
        let squeeze = Squeeze(cuts)
        var result: [(start: Double, end: Double)] = []
        for talk in talks(parts, squeeze: squeeze) where !talk.seams.isEmpty {
            let found = SpokenTidy.find(words: talk.words, quiet: talk.quiet, lower: talk.lower, upper: talk.upper,
                                        options: SpokenTidy.Options(retakes: true, fillers: false, level: min(level, 0)))
            for drop in found where drop.after - drop.end <= longestPause + 0.001 {
                // つなぎ目も詰めた所も無ければ、素材の上でもう見てある
                guard talk.seams.contains(where: { $0 > drop.start - 0.001 && $0 < drop.after + 0.001 }) else { continue }
                let bounds = cut(before: drop.before, start: drop.start, end: drop.end, after: drop.after, lower: talk.lower)
                let start = squeeze.original(bounds.start, after: false)
                let end = squeeze.original(bounds.end, after: true)
                guard end - start >= 0.1, canCut(from: start, to: end, parts: talk.parts) else { continue }
                result.append((start: start, end: end))
            }
        }
        return result.sorted { $0.start < $1.start }
    }

    /// 決めきれない所 1 つ(切る範囲と、その種類)
    struct Doubt: Equatable {
        var kind: SpokenTidy.Doubt.Kind
        var start: Double
        var end: Double
        var length: Double { end - start }
    }

    /// 決めきれない所(長いものから limit 個までを、始まりの順に)。parts は、整理まで済んだできあがり
    static func doubts(parts: [Part], level: Int, limit: Int = 3) -> [Doubt] {
        var all: [Doubt] = []
        for talk in talks(parts, squeeze: Squeeze([])) {
            for item in SpokenTidy.doubts(words: talk.words, quiet: talk.quiet, lower: talk.lower, upper: talk.upper,
                                          level: level, limit: limit) {
                // 外したあとに続く話が無い所は聞かない
                guard talk.upper - item.after >= 0.3 else { continue }
                let bounds = cut(before: item.before, start: item.start, end: item.end, after: item.after, lower: talk.lower)
                guard canCut(from: bounds.start, to: bounds.end, parts: talk.parts) else { continue }
                all.append(Doubt(kind: item.kind, start: bounds.start, end: bounds.end))
            }
        }
        all.sort { $0.length != $1.length ? $0.length > $1.length : $0.start < $1.start }
        return all.prefix(limit).sorted { $0.start < $1.start }
    }

    // MARK: - 部品

    /// 切る範囲: 前の間は 0.15 秒まで残し、あとの間は 0.15 秒まで詰める(TalkCleanup と同じ)
    private static func cut(before: Double, start: Double, end: Double, after: Double, lower: Double) -> (start: Double, end: Double) {
        (start: before <= lower + 0.05 ? lower : start - min(pad, (start - before) / 2),
         end: after - min(pad, (after - end) / 2))
    }

    /// つなぎで重なっている所にかからないか(そこは切られずに残り、言葉の切れ端だけが聞こえるため)
    private static func canCut(from start: Double, to end: Double, parts: ArraySlice<Part>) -> Bool {
        for part in parts {
            if part.headRoom > 0.001, start < part.start + part.headRoom - 0.001, end > part.start + 0.001 { return false }
            if part.tailRoom > 0.001, end > part.end - part.tailRoom + 0.001, start < part.end - 0.001 { return false }
        }
        return true
    }

    /// ひと続きの話(時刻は、詰めたあとの秒)
    private struct Talk {
        var words: [TimedToken] = []
        var quiet: [ClosedRange<Double>] = []
        var lower: Double
        var upper: Double
        /// 切れ端のつなぎ目と、詰めた所
        var seams: [Double] = []
        var parts: ArraySlice<Part>
    }

    private static func talks(_ parts: [Part], squeeze: Squeeze) -> [Talk] {
        var result: [Talk] = []
        var first = 0
        while first < parts.count {
            var last = first
            while last + 1 < parts.count, parts[last].continues { last += 1 }
            var talk = Talk(lower: squeeze.moved(parts[first].start), upper: squeeze.moved(parts[last].end), parts: parts[first...last])
            for (k, part) in talk.parts.enumerated() {
                for word in part.words where !squeeze.hides((word.start + word.end) / 2) {
                    let start = squeeze.moved(max(word.start, part.start))
                    let end = squeeze.moved(min(word.end, part.end))
                    if end > start { talk.words.append(TimedToken(text: word.text, start: start, end: end)) }
                }
                for range in part.quiet {
                    let start = squeeze.moved(max(range.lowerBound, part.start))
                    let end = squeeze.moved(min(range.upperBound, part.end))
                    if end > start { talk.quiet.append(start...end) }
                }
                if first + k < last { talk.seams.append(squeeze.moved(part.end)) }
            }
            for item in squeeze.cuts where item.start < parts[last].end && item.end > parts[first].start {
                talk.seams.append(squeeze.moved(item.start))
            }
            // つなぎ目は、音のない所で切ってある。測った間が短くても、そこで必ずひと息を区切る
            for seam in talk.seams { talk.quiet.append((seam - 0.05)...(seam + 0.05)) }
            if !talk.words.isEmpty { result.append(talk) }
            first = last + 1
        }
        return result
    }

    /// cuts を取り除いて前へ詰めたときの時刻と、その逆
    struct Squeeze {
        let cuts: [(start: Double, end: Double)]

        init(_ input: [(start: Double, end: Double)]) {
            var list: [(start: Double, end: Double)] = []
            for item in input.filter({ $0.end > $0.start }).sorted(by: { $0.start < $1.start }) {
                if let last = list.last, item.start <= last.end {
                    list[list.count - 1].end = max(last.end, item.end)
                } else {
                    list.append(item)
                }
            }
            cuts = list
        }

        /// 詰める所の中か
        func hides(_ time: Double) -> Bool { cuts.contains { time > $0.start && time < $0.end } }

        func moved(_ time: Double) -> Double {
            var gone = 0.0
            for item in cuts {
                guard item.start < time else { break }
                gone += min(item.end, time) - item.start
            }
            return time - gone
        }

        /// 詰める前の時刻。詰めた所ちょうどなら、after でその後ろ側、そうでなければ前側
        func original(_ time: Double, after: Bool) -> Double {
            var result = time
            for item in cuts {
                guard after ? item.start <= result + 1e-6 : item.start < result - 1e-6 else { break }
                result += item.end - item.start
            }
            return result
        }
    }
}
