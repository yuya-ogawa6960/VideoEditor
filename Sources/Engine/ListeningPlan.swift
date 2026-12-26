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
            // 動画に出てくる順(divided が、同じ所の 1 回目と 2 回目を見分けるのに使う)
            wide.members.sort()
            let length = group.members.compactMap { pieces[$0].sourceLength }.max()
            wide.start = max(0, min(group.start, group.start - margin))
            wide.end = max(group.end, min(group.end + margin, length ?? .infinity))
            return wide
        }
    }

    /// 広く聞いた言葉を、動画に残した切れ端(元素材の秒。動画に出てくる順)ごとに分ける(答えは pieces と同じ順)。
    /// 言葉は、話している所が残っている切れ端のものとし(homes)、はみ出した時刻は縁にそろえる
    static func divided(_ tokens: [TimedToken], among pieces: [(start: Double, end: Double)]) -> [[TimedToken]] {
        var result = [[TimedToken]](repeating: [], count: pieces.count)
        // 伸びた言葉をどちらの端で話しているかは、文を分ける前の並びで考える
        let sides = tokens.indices.map { isStretched(tokens[$0]) ? side(of: $0, in: tokens) : nil }
        let speed = pace(of: tokens)
        for use in uses(of: pieces) {
            let own = use.map { pieces[$0] }
            let parts = tokens.indices.map { wordsOnEdge($0, of: tokens, pace: speed, own) }
            var words: [TimedToken] = []
            var known: [Side?] = []
            for (index, part) in parts.enumerated() {
                words += part
                known += part.count == 1 ? [sides[index]] : [Side?](repeating: nil, count: part.count)
            }
            var rest = homes(of: words, sides: known, among: own)[...]
            for (token, part) in zip(tokens, parts) {
                let places = rest.prefix(part.count)
                rest = rest.dropFirst(part.count)
                // 分けた言葉が全部同じ切れ端に入るなら、分けずに入れる
                let isWhole = Set(places).count == 1
                for (word, place) in zip(isWhole ? [token] : part, places) {
                    guard let place else { continue }
                    var kept = word
                    kept.start = min(max(kept.start, own[place].start), own[place].end)
                    kept.end = min(max(kept.end, kept.start), own[place].end)
                    result[use[place]].append(kept)
                }
            }
        }
        return result
    }

    /// 同じ所を 2 回使った動画(冒頭の見せ場と本編など)を、1 回目と 2 回目に分ける(pieces の番号)。
    /// まとめて分けると、2 つのうち片方にしか言葉が入らないことがあった。並べ替えただけの切れ端は、1 つにまとめる
    private static func uses(of pieces: [(start: Double, end: Double)]) -> [[Int]] {
        // 元の動画の順に進んでいる間は、ひと続き
        var runs: [[Int]] = []
        for index in pieces.indices {
            if let last = runs.last?.last, pieces[index].start >= pieces[last].end - 0.001 {
                runs[runs.count - 1].append(index)
            } else {
                runs.append([index])
            }
        }
        func overlap(_ a: Int, _ b: Int) -> Bool {
            pieces[a].start < pieces[b].end - 0.001 && pieces[a].end > pieces[b].start + 0.001
        }
        var result: [[Int]] = []
        for run in runs {
            if let k = result.firstIndex(where: { use in !run.contains { a in use.contains { overlap(a, $0) } } }) {
                result[k] += run
            } else {
                result.append(run)
            }
        }
        return result
    }

    /// 広く聞いた言葉のうち、start〜end(元素材の秒)で話しているもの
    static func words(_ tokens: [TimedToken], from start: Double, to end: Double) -> [TimedToken] {
        divided(tokens, among: [(start: start, end: end)])[0]
    }

    /// 言葉をどの切れ端に入れるか(答えは words と同じ順で、pieces の番号。どこにも残っていなければ nil)。
    /// sides: 伸びた言葉を、どちらの端で話しているか(words と同じ順。分からなければ nil)
    ///
    /// 音声認識の言葉の時刻は、前後の間まで伸びていることがある。間を詰めた動画では、伸びた言葉の真ん中が、外した間に入り、
    /// 話しているのに字幕から消えたり、切ったはずの言葉が戻ってきたりしていた。伸びた言葉は、どちらの端で話しているかを
    /// 前後の言葉から考えて(side)、そこが残っている切れ端に入れる
    private static func homes(of words: [TimedToken], sides: [Side?], among pieces: [(start: Double, end: Double)]) -> [Int?] {
        func shared(_ k: Int, _ start: Double, _ end: Double) -> Double { min(end, pieces[k].end) - max(start, pieces[k].start) }
        func pieceAt(_ time: Double) -> Int? { pieces.indices.first { time >= pieces[$0].start && time < pieces[$0].end } }
        /// 話すのにかかる長さの、だいたい半分
        func need(_ word: TimedToken) -> Double { max(0.16, spokenSeconds(word.text) * 0.6) }
        /// 言葉の頭(終わり)の、話している所が半分以上残っている切れ端
        func keptPiece(_ word: TimedToken, on side: Side) -> Int? {
            let length = min(word.end - word.start, max(0.16, spokenSeconds(word.text) * 1.2))
            let start = side == .start ? word.start : word.end - length
            guard let k = pieces.indices.max(by: { shared($0, start, start + length) < shared($1, start, start + length) }),
                  shared(k, start, start + length) >= length * 0.5 else { return nil }
            return k
        }

        var result = [Int?](repeating: nil, count: words.count)
        var unsure: [Int] = []
        for index in words.indices {
            let word = words[index]
            if !isStretched(word) {
                result[index] = pieceAt(center(word))
            } else if let side = sides[index] {
                result[index] = keptPiece(word, on: side)
            } else {
                unsure.append(index)
            }
        }
        // どちらの端か分からないもの
        let isUnsure = Set(unsure)
        for index in unsure {
            let word = words[index]
            let middle = center(word)
            if let usual = pieceAt(middle) {
                result[index] = usual
                continue
            }
            // 文の頭の言葉は、たいてい間の後ろで話している
            if opensTalk(index, in: words), !endsWithMark(word.text), let k = keptPiece(word, on: .end) {
                result[index] = k
                continue
            }
            var roomy = pieces.indices.filter { shared($0, word.start, word.end) >= need(word) }
            // 外した所に、ほかの言葉もあるとき(言い直しを切った所など)は、残した所から話し始めた言葉だけを入れる
            // (切った言葉が、縁まで伸びて戻ってこないように)
            let lower = pieces.map { $0.end }.filter { $0 <= middle }.max() ?? -.infinity
            let upper = pieces.map { $0.start }.filter { $0 > middle }.min() ?? .infinity
            let hasCutWords = words.indices.contains {
                result[$0] == nil && !isUnsure.contains($0) && center(words[$0]) >= lower && center(words[$0]) < upper
            }
            if hasCutWords { roomy = roomy.filter { word.start >= pieces[$0].start - 0.05 } }
            result[index] = index == 0 && !endsWithMark(word.text)
                ? roomy.max { min(word.end, pieces[$0].end) < min(word.end, pieces[$1].end) }
                : roomy.max { shared($0, word.start, word.end) < shared($1, word.start, word.end) }
        }
        // 言葉が 1 つも入らない短い切れ端に、伸びた言葉がかかっていれば、そこがその言葉を話している所
        // (間の途中で一言だけ話した「です」など。長い切れ端は、景色だけの所かもしれないので入れない)
        var used = Set(result.compactMap { $0 })
        for index in words.indices where result[index] == nil && isStretched(words[index]) {
            let word = words[index]
            guard let k = pieces.indices.first(where: {
                !used.contains($0) && pieces[$0].end - pieces[$0].start <= spokenSeconds(word.text) * 1.5 + 0.6
                    && shared($0, word.start, word.end) >= need(word)
            }) else { continue }
            result[index] = k
            used.insert(k)
        }
        return result
    }

    /// 伸びた言葉の、どちらの端で話しているか
    private enum Side { case start, end }

    /// 伸びた言葉(isStretched)の、どちらの端で話しているか(分からなければ nil)。
    /// 「〜です。」や助詞は、前の言葉に続けて話すので、頭。「。」のすぐ後ろの言葉や、助詞の前の言葉は、後ろの言葉に続けて話すので、終わり
    private static func side(of index: Int, in words: [TimedToken]) -> Side? {
        let word = words[index]
        let isLast = index + 1 >= words.count
        let opens = opensTalk(index, in: words)
        // 「で、」「と、」は、文の頭の「で、明日は」のこともある
        let leads = !isLast && followsOn(words[index + 1].text) && !endsWithComma(words[index + 1].text) && !endsWithMark(word.text)
        // この言葉の前(後ろ)に、まだ間が残っている。残っている側には伸びていない
        let pauseBefore = index > 0 && word.start - words[index - 1].end > 0.25
        let pauseAfter = !isLast && words[index + 1].start - word.end > 0.25
        let closes = endsTalk(word.text) || followsOn(word.text)
        switch (closes, opens || leads) {
        case (true, false):
            return pauseAfter && !pauseBefore ? nil : .start
        case (false, true):
            if pauseBefore { return pauseAfter ? .end : .start }
            // 前の言葉も伸びていると、間を 2 つの言葉で分けていて、どこまでが前の言葉か分からない
            return opens && !leads && isStretched(words[index - 1]) ? nil : .end
        default:
            if pauseBefore != pauseAfter { return pauseBefore ? .start : .end }
            // 「はい。」のような一言の文。となりの片方だけが伸びていれば、そちら側の間は、となりの言葉が持っている
            guard closes, !pauseBefore else { return nil }
            let isBeforeStretched = index > 0 && isStretched(words[index - 1])
            let isAfterStretched = !isLast && isStretched(words[index + 1])
            return isBeforeStretched == isAfterStretched ? nil : isBeforeStretched ? .start : .end
        }
    }

    /// 文の頭の言葉か(前の言葉が、句読点か「です」「ますね」などで終わっている)
    private static func opensTalk(_ index: Int, in words: [TimedToken]) -> Bool {
        guard index > 0 else { return false }
        let before = words[index - 1].text
        return endsWithMark(before) || (endsTalk(before) && !followsOn(words[index].text))
    }

    /// 文の終わりまで話した言葉か(句読点か、「です」「ますね」などで終わっている)
    private static func endsTalk(_ text: String) -> Bool {
        let word = bare(text)
        return endsWithMark(text) || endings.contains(word) || phraseEndings.contains { word.hasSuffix($0) }
    }

    /// 文の終わりになることの多い言葉(音声認識が「。」を付けないとき)
    private static let endings: Set<String> = [
        "です", "ます", "ました", "ません", "でした", "でしょう", "ましょう", "ください", "よ", "ね", "よね", "だよ", "だね", "かな",
        "ですね", "ますね", "ですよ", "ますよ", "ましたね", "ましたよ",
    ]
    /// 文がひとかたまりで届いたときも、終わりの形で見分けられるもの(「かな」は「さかな」にもあるので入れない)
    private static let phraseEndings = ["です", "ます", "ました", "ません", "でした", "でしょう", "ましょう", "ください"]
    private static let endingsThatFollow: Set<String> = ["よね", "だよ", "だね", "かな", "ですね", "ますね", "ですよ", "ますよ", "ましたね", "ましたよ"]

    /// すぐ前の言葉に続けて話す言葉か(助詞・「です」「ました」「よね」)
    private static func followsOn(_ text: String) -> Bool {
        let word = bare(text)
        return SubtitleSegmenter.japaneseAttached.contains(word) || endingsThatFollow.contains(word)
    }

    private static func bare(_ text: String) -> String { text.trimmingCharacters(in: marksAndSpaces) }
    private static let marksAndSpaces = CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines)

    private static func endsWithComma(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).last.map { "、,，".contains($0) } ?? false
    }

    /// 長いひとかたまり(文)で届いた言葉が切れ端の縁にかかるときは、単語ごとに分ける(時刻は、話すのにかかる長さから考える)。
    /// 1 つの単語・「1800円」のような数と、動画に残した所にまるごと入るものは、そのまま
    private static func wordsOnEdge(_ index: Int, of tokens: [TimedToken], pace: Double,
                                    _ pieces: [(start: Double, end: Double)]) -> [TimedToken] {
        let token = tokens[index]
        guard bare(token.text).count >= 4, token.end > token.start,
              pieces.contains(where: { token.start < $0.end && token.end > $0.start }),
              !pieces.contains(where: { token.start >= $0.start - 0.05 && token.end <= $0.end + 0.05 }) else { return [token] }
        let isJapanese = token.text.unicodeScalars.contains { (0x3041...0x9FFF).contains($0.value) }
        var parts: [String] = []
        for piece in TranscriptionTokenUtilities.wordPieces(token.text, language: isJapanese ? "ja" : "en") {
            // 「行き」「まし」「た」や、「1800」「円」、「twenty-」「five」は分けない
            if let last = parts.last,
               (isJapanese && !endsWithMark(last) && SubtitleSegmenter.attaches(bare(piece), to: last))
                || isSameNumber(last, piece, isJapanese: isJapanese) {
                parts[parts.count - 1] = last + piece
            } else {
                parts.append(piece)
            }
        }
        guard parts.count >= 2 else { return [token] }
        let lengths = parts.map { max(0.05, spokenSeconds($0) * pace) }
        let spoken = lengths.reduce(0, +)
        /// start から話し始めたとみて、言葉に時刻を付ける
        func laid(from start: Double, scale: Double) -> [TimedToken] {
            var time = start
            return zip(parts, lengths).map { text, length in
                var word = token
                word.text = text
                word.start = time
                time += length * scale
                word.end = time
                return word
            }
        }
        let even = laid(from: token.start, scale: (token.end - token.start) / spoken)
        // 話すのにかかる長さより長いものは、前や後ろの間まで入っている。割合で広げると、話していない所にも言葉が散らばって、
        // 間を詰めた動画で抜けてしまう。間は前か後ろにまとめて、残した所にいちばんよく合う置き方を選ぶ
        guard token.end - token.start > spoken * 1.2 + 0.2 else { return even }
        /// 残した所に入る言葉の長さ
        func fit(_ words: [TimedToken]) -> Double {
            zip(words, lengths).reduce(0) { sum, item in
                let middle = center(item.0)
                return pieces.contains { middle >= $0.start && middle < $0.end } ? sum + item.1 : sum
            }
        }
        let scale = 1.1
        let latest = token.end - spoken * scale
        let early = laid(from: token.start, scale: scale)
        let late = laid(from: latest, scale: scale)
        let known = side(of: index, in: tokens).map { $0 == .start ? early : late }
        if let known, fit(known) >= spoken * 0.5 { return known }
        // 残した所は、たいてい話し始めの少し前から始まっている。その頭にそろえた置き方も試す
        let heads = pieces.map(\.start).filter { $0 > token.start && $0 < token.end }
        var best = early
        for start in [latest] + heads.map({ min($0 + 0.1, latest) }) {
            let other = laid(from: start, scale: scale)
            if fit(other) > fit(best) + 0.01 { best = other }
        }
        if let known { return fit(best) >= spoken * 0.8 ? best : known }
        return fit(best) > fit(even) ? best : even
    }

    /// 話す速さ(spokenSeconds に掛ける)。早口の人は、目安より短くなる。
    /// 目安より遅いときは、ゆっくり話しているのか、間まで伸びているのかを見分けられないので、目安のまま
    private static func pace(of tokens: [TimedToken]) -> Double {
        let ratios = tokens.compactMap { token -> Double? in
            let usual = spokenSeconds(token.text)
            return usual >= 0.35 ? (token.end - token.start) / usual : nil
        }.sorted()
        guard ratios.count >= 5 else { return 1 }
        return min(1, max(0.6, ratios[(ratios.count - 1) / 4]))
    }

    /// 続けて 1 つに読む数か(「1800」と「円」、「12:」と「30」、「twenty-」と「five」)
    private static func isSameNumber(_ last: String, _ next: String, isJapanese: Bool) -> Bool {
        func isDigit(_ c: Character?) -> Bool { c.map { $0.isNumber || "一二三四五六七八九十百千万億".contains($0) } ?? false }
        guard let end = last.last else { return false }
        if "-‐–".contains(end) { return true }
        if isDigit(end) { return isJapanese }
        return ":：.．,，/".contains(end) && isDigit(last.dropLast().last) && isDigit(next.first)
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
