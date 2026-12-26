import Foundation

// =====================================================================
// 文字起こしで、一度に聞く範囲の決め方と、聞いた言葉の分け方(純粋関数。言葉の切れ目だけ、単語分けの道具を借りる)。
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

    /// 広く聞いた言葉を、動画に残した切れ端(元素材の秒)ごとに分ける(答えは pieces と同じ順)。
    /// 言葉は、真ん中が入っている切れ端のものとし(homes)、はみ出した時刻は縁にそろえる
    static func divided(_ tokens: [TimedToken], among pieces: [(start: Double, end: Double)]) -> [[TimedToken]] {
        let words = tokens.flatMap { wordsOnEdge($0, pieces) }
        var result = [[TimedToken]](repeating: [], count: pieces.count)
        for index in words.indices {
            for k in homes(of: index, in: words, among: pieces) {
                var kept = words[index]
                kept.start = min(max(kept.start, pieces[k].start), pieces[k].end)
                kept.end = min(max(kept.end, kept.start), pieces[k].end)
                result[k].append(kept)
            }
        }
        return result
    }

    /// 広く聞いた言葉のうち、start〜end(元素材の秒)で話しているもの
    static func words(_ tokens: [TimedToken], from start: Double, to end: Double) -> [TimedToken] {
        divided(tokens, among: [(start: start, end: end)])[0]
    }

    /// 言葉をどの切れ端に入れるか(pieces の番号。どこにも残っていなければ空)。
    ///
    /// 音声認識の言葉の時刻は、前後の間まで伸びていることがある。間を詰めた動画では、伸びた言葉の真ん中が、外した間に入り、
    /// 話しているのに字幕から消えていた。そういう言葉は、話すのにかかる長さだけ重なっている切れ端に入れる
    private static func homes(of index: Int, in words: [TimedToken], among pieces: [(start: Double, end: Double)]) -> [Int] {
        let word = words[index]
        let middle = center(word)
        let usual = pieces.indices.filter { middle >= pieces[$0].start && middle < pieces[$0].end }
        guard isStretched(word) else { return usual }
        func from(_ k: Int) -> Double { max(word.start, pieces[k].start) }
        func to(_ k: Int) -> Double { min(word.end, pieces[k].end) }
        let need = max(0.16, spokenSeconds(word.text) * 0.6)
        var roomy = pieces.indices.filter { to($0) - from($0) >= need }
        if usual.isEmpty {
            // 外した所に、ほかの言葉もあるとき(言い直しを切った所など)は、残した所から話し始めた言葉だけを入れる
            // (切った言葉が、縁まで伸びて戻ってこないように)
            let lower = pieces.map { $0.end }.filter { $0 <= middle }.max() ?? -.infinity
            let upper = pieces.map { $0.start }.filter { $0 > middle }.min() ?? .infinity
            let hasOthers = words.indices.contains { $0 != index && center(words[$0]) >= lower && center(words[$0]) < upper }
            if hasOthers { roomy = roomy.filter { word.start >= pieces[$0].start - 0.05 } }
        }
        let endsTalk = endsWithMark(word.text)
        let opensTalk = index == 0 || endsWithMark(words[index - 1].text)
        var best: Int?
        if endsTalk, !opensTalk {
            // 「〜です。」は、間の前で話している
            best = roomy.min { from($0) < from($1) }
        } else if usual.isEmpty {
            // 文の頭の言葉は、間の後ろで話している。ほかは、長く重なる方
            best = opensTalk && !endsTalk ? roomy.max { to($0) < to($1) } : roomy.max { to($0) - from($0) < to($1) - from($1) }
        }
        guard let best else { return usual }
        // 同じ所を 2 回使った動画では、両方に入れる
        return roomy.filter { abs(from($0) - from(best)) < 0.05 && abs(to($0) - to(best)) < 0.05 }
    }

    /// 長いひとかたまり(文)で届いた言葉が切れ端の縁にかかるときは、単語ごとに分ける(時刻は、話すのにかかる長さの割合で割り振る)。
    /// 1 つの単語と、動画に残した所にまるごと入るものは、そのまま
    private static func wordsOnEdge(_ token: TimedToken, _ pieces: [(start: Double, end: Double)]) -> [TimedToken] {
        guard token.text.count >= 4, token.end > token.start,
              pieces.contains(where: { token.start < $0.end && token.end > $0.start }),
              !pieces.contains(where: { token.start >= $0.start - 0.05 && token.end <= $0.end + 0.05 }) else { return [token] }
        let isJapanese = token.text.unicodeScalars.contains { (0x3041...0x9FFF).contains($0.value) }
        var parts: [String] = []
        for piece in TranscriptionTokenUtilities.wordPieces(token.text, language: isJapanese ? "ja" : "en") {
            // 「行き」「まし」「た」は分けない
            if isJapanese, let last = parts.last, !endsWithMark(last),
               SubtitleSegmenter.attaches(piece.trimmingCharacters(in: .punctuationCharacters), to: last) {
                parts[parts.count - 1] = last + piece
            } else {
                parts.append(piece)
            }
        }
        guard parts.count >= 2 else { return [token] }
        let lengths = parts.map { max(0.05, spokenSeconds($0)) }
        let scale = (token.end - token.start) / lengths.reduce(0, +)
        var time = token.start
        return zip(parts, lengths).map { text, length in
            var word = token
            word.text = text
            word.start = time
            time += length * scale
            word.end = time
            return word
        }
    }

    /// 話すのにかかる長さの目安(秒)。かな 1 文字 0.13 秒、漢字・数字 0.25 秒、英字 0.07 秒
    static func spokenSeconds(_ text: String) -> Double {
        text.unicodeScalars.reduce(0) { sum, scalar in
            switch scalar.value {
            case 0x3041...0x30FF, 0xFF66...0xFF9F: return sum + 0.13
            case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0x3005, 0x30...0x39, 0xFF10...0xFF19: return sum + 0.25
            default: return CharacterSet.letters.contains(scalar) ? sum + 0.07 : sum
            }
        }
    }

    /// 時刻が前後の間まで伸びているか(話すのにかかる長さより、ずっと長い)
    static func isStretched(_ token: TimedToken) -> Bool {
        token.end - token.start > spokenSeconds(token.text) * 1.5 + 0.2
    }

    private static func center(_ token: TimedToken) -> Double { (token.start + token.end) / 2 }

    private static func endsWithMark(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).last.map { "。．.！!？?、,".contains($0) } ?? false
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
            // 2 回の聞き取りで時刻が半分よりずれると、同じ言葉が 2 つ並ぶ(「お店」「お店」)。始まりが近い同じ言葉は 1 つにする
            var heard = isFirst ? [] : Array(result.suffix(6))
            for word in mine {
                if let same = heard.firstIndex(where: { $0.text == word.text && abs($0.start - word.start) < 0.3 }) {
                    heard.remove(at: same)
                    continue
                }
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
