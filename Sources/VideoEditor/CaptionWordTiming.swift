import Foundation

// =====================================================================
// 文を直した字幕の、言葉ごとの時刻(純粋関数。Foundation だけに依存)。
//
// 句読点を足したり、聞き間違いを 1 文字直したりすると、単語の分かれ方が変わる。1.12.139 までは、単語の数が変わると
// 聞き取った時刻を捨てて、文字数で等分していた。そのため、AI が仕上げた字幕では、1 文字ずつ出る字幕や色の変わる字幕が
// 声とずれ、動画を切ると、どの言葉が消えたのかも分からなくなっていた(「カット後に要確認」)。
// ここでは、直す前と後の文字を突き合わせ、変わっていない文字は聞き取った時刻のまま使う
// =====================================================================

enum CaptionWordTiming {
    struct Aligned: Equatable {
        var words: [SubtitleWord]
        /// 直した文の文字のうち、聞き取った時刻をそのまま使えたものの割合(0〜1)
        var kept: Double
    }

    /// これより合わない文は、別の文とみなす(呼ぶ側が文字数で等分する)
    static let minimumKept: Double = 0.4
    /// 1 つの言葉の最短(秒)。長さの無い言葉があると、動画を切ったときに扱えない
    static let shortest: Double = 0.04

    /// words: 聞き取った単語(時刻順)、pieces: 直した文を分けたもの(つなぐと直した文になる)。
    /// 合わせられなければ nil。返す単語は時刻順で、重ならず、start...end に収まる
    static func align(_ words: [SubtitleWord], to pieces: [String], start: Double, end: Double) -> Aligned? {
        // 1 文字ごとの時刻(単語の中は等分)
        var old: [Character] = []
        var from: [Double] = []
        var to: [Double] = []
        for word in words {
            let letters = Self.letters(word.text)
            let length = max(0, word.end - word.start)
            for (k, letter) in letters.enumerated() {
                old.append(letter)
                from.append(word.start + length * Double(k) / Double(letters.count))
                to.append(word.start + length * Double(k + 1) / Double(letters.count))
            }
        }
        var new: [Character] = []
        var owner: [Int] = []
        for (index, piece) in pieces.enumerated() {
            for letter in Self.letters(piece) {
                new.append(letter)
                owner.append(index)
            }
        }
        guard !old.isEmpty, !new.isEmpty, old.count <= 600, new.count <= 600, end > start,
              end - start >= shortest * Double(pieces.count) else { return nil }

        let match = Self.match(old, new)
        let matched = match.filter { $0 >= 0 }.count
        let kept = Double(matched) / Double(new.count)
        guard kept >= minimumKept else { return nil }

        // 変わった文字は、置き換わった元の文字の区間を分け合う。足した文字は、前の文字のすぐ後ろの短い区間
        var starts = [Double](repeating: 0, count: new.count)
        var ends = starts
        var i = 0
        while i < new.count {
            if match[i] >= 0 {
                starts[i] = from[match[i]]
                ends[i] = to[match[i]]
                i += 1
                continue
            }
            var j = i
            while j < new.count, match[j] < 0 { j += 1 }
            let before = i > 0 ? match[i - 1] : -1
            let after = j < new.count ? match[j] : old.count
            let count = Double(j - i)
            var lower: Double
            var upper: Double
            if after - before > 1 {
                lower = from[before + 1]
                upper = to[after - 1]
            } else if before >= 0 {
                lower = to[before]
                upper = min(lower + 0.15 * count, after < old.count ? from[after] : max(lower, end))
            } else {
                upper = from[after]
                lower = max(start, upper - 0.15 * count)
            }
            upper = max(lower, upper)
            for k in i..<j {
                starts[k] = lower + (upper - lower) * Double(k - i) / count
                ends[k] = lower + (upper - lower) * Double(k - i + 1) / count
            }
            i = j
        }

        // 文字 → 言葉
        var result = pieces.map { SubtitleWord(text: $0, start: .infinity, end: -.infinity) }
        for k in new.indices {
            result[owner[k]].start = min(result[owner[k]].start, starts[k])
            result[owner[k]].end = max(result[owner[k]].end, ends[k])
        }
        // 記号だけの言葉は、前の言葉の終わりに置く
        var cursor = start
        for k in result.indices {
            if !result[k].start.isFinite {
                result[k].start = cursor
                result[k].end = cursor
            }
            cursor = max(cursor, result[k].end)
        }
        return Aligned(words: spaced(result, start: start, end: end), kept: kept)
    }

    /// 時刻順・重ならない・短すぎない・start...end の中、に整える
    static func spaced(_ words: [SubtitleWord], start: Double, end: Double) -> [SubtitleWord] {
        var result = words
        let count = result.count
        guard count > 0 else { return result }
        let least = min(shortest, (end - start) / Double(count))
        // 前から: 前の言葉の終わりより前に始めない。後ろに残る言葉の分の長さは空けておく
        var cursor = start
        for k in 0..<count {
            let room = end - least * Double(count - k)
            let from = min(max(result[k].start, cursor), room)
            // 次の言葉と重なるときは、次の始まりで終える(次の始まりが早すぎるときは最短の長さ)
            var to = max(result[k].end, from + least)
            if k + 1 < count {
                to = min(to, max(from + least, result[k + 1].start))
                to = min(to, end - least * Double(count - k - 1))
            }
            to = max(from + least, min(to, end))
            result[k].start = from
            result[k].end = to
            cursor = to
        }
        return result
    }

    /// 比べる文字(小文字。空白・記号を除く)
    private static func letters(_ text: String) -> [Character] {
        text.lowercased().filter { !$0.isWhitespace && !$0.isPunctuation && !$0.isSymbol }
    }

    /// new の各文字に合う old の位置(無ければ -1)。順番を保ったまま、いちばん多く合う組み合わせ
    private static func match(_ old: [Character], _ new: [Character]) -> [Int] {
        var result = [Int](repeating: -1, count: new.count)
        // 頭と終わりの同じ所は先に合わせる(ふつうの直しは、ほとんどがここで終わる)
        var head = 0
        while head < old.count, head < new.count, old[head] == new[head] {
            result[head] = head
            head += 1
        }
        var tail = 0
        while tail < old.count - head, tail < new.count - head, old[old.count - 1 - tail] == new[new.count - 1 - tail] {
            result[new.count - 1 - tail] = old.count - 1 - tail
            tail += 1
        }
        let a = Array(old[head..<(old.count - tail)])
        let b = Array(new[head..<(new.count - tail)])
        guard !a.isEmpty, !b.isEmpty else { return result }
        var table = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                table[i][j] = a[i] == b[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
            }
        }
        var i = 0
        var j = 0
        while i < a.count, j < b.count {
            if a[i] == b[j] {
                result[head + j] = head + i
                i += 1
                j += 1
            } else if table[i + 1][j] >= table[i][j + 1] {
                i += 1
            } else {
                j += 1
            }
        }
        return result
    }
}
