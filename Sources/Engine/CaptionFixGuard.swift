import Foundation

// =====================================================================
// 字幕の AI 仕上げで、直した文を使ってよいかの確かめ(純粋関数。Foundation だけに依存)。
//
// AI は音を聞いていない。文として自然でも、話した内容と違う直しをすることがあり、数や打ち消しの 1 文字の違いは、
// 文字の重なり(SubtitlePolisher.similarity)では見つからない。次のどれかに当たる直しは使わず、聞き取ったままの文を残す:
//   1. 数・金額・時刻が変わった(1800円 → 180円、12:30 → 30)
//   2. 打ち消しが増えた・消えた(行かない → 行く、行かへん → 行く、「ううん」→「うん」)
//   3. 利用者が登録した言葉(店や人の名前)が消えた
//   4. 短い言葉が、別の言葉になった(「うん」→「はい」)
// 迷うときは「使わない」側に倒す(元の文が残るだけで、間違いは増えない)
// =====================================================================

enum CaptionFixGuard {

    /// 話した内容(数・打ち消し・登録した言葉)が変わっていないか
    static func keepsMeaning(original: String, candidate: String, terms: [String] = []) -> Bool {
        keepsNumbers(original: original, candidate: candidate)
            && keepsDenials(original: original, candidate: candidate)
            && keepsTerms(terms, original: original, candidate: candidate)
    }

    /// 打ち消しが増えたり消えたりしていないか
    static func keepsDenials(original: String, candidate: String) -> Bool {
        var a = original.trimmingCharacters(in: .whitespacesAndNewlines)
        var b = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        // 両方が同じ返事で始まるなら、返事は外して比べる(「いやそれは…」→「いや、それは…」の「、」で、数え方が変わるため)。
        // 「いやいや全然…」のように、続けて言うこともある
        while let reply = ["ううん", "いいえ", "いや"].first(where: { a.hasPrefix($0) && b.hasPrefix($0) }) {
            a.removeFirst(reply.count)
            b.removeFirst(reply.count)
        }
        return negations(in: a) == negations(in: b)
    }

    /// 元の文にあった登録した言葉が、直した文にも全部あるか
    static func keepsTerms(_ terms: [String], original: String, candidate: String) -> Bool {
        terms.allSatisfy { $0.isEmpty || !original.contains($0) || candidate.contains($0) }
    }

    // MARK: - 数

    /// 文の中の数。値は同じ形の文字にそろえてある(1,800・千八百 → "1800")
    struct Numbers: Equatable {
        /// 算用数字を含む数
        var arabic: Set<String> = []
        /// 漢字・英語の言葉で書いた、はっきり数とわかる数(2 文字以上か、後ろに「円」「時」などが付く)
        var written: Set<String> = []
        /// 語の一部かもしれない数字(「一緒」の一、「千葉」の千)
        var loose: Set<String> = []
        /// 「一時」「一回」のように、はっきり数とわかる 1 がある
        /// (1 は「一緒」「一番」のように数でない使い方が多いので、written には入れず loose に入れる)
        var hasClearOne = false

        var all: Set<String> { arabic.union(written).union(loose) }
        var hasAny: Bool { !arabic.isEmpty || !written.isEmpty || hasClearOne }
    }

    /// 元の文の数が全部残り、元に無い数が足されていないか
    static func keepsNumbers(original: String, candidate: String) -> Bool {
        let before = numbers(in: original)
        let after = numbers(in: candidate)
        guard before.arabic.union(before.written).isSubset(of: after.all) else { return false }
        // 算用数字は、元に無い数を足さない(「さんじ」→「3時」も、聞き取りのままにする)
        guard after.arabic.isSubset(of: before.all) else { return false }
        // 元に数があるときは、漢数字でも別の数を足さない(「一時」→「七時」)。元に数が無いときの漢数字は、
        // 「じゅうぶん」→「十分」のような書き方の直しのことが多いので見ない
        return !before.hasAny || after.written.isSubset(of: before.all)
    }

    static func numbers(in text: String) -> Numbers {
        let c = Array(text.precomposedStringWithCompatibilityMapping.lowercased())
        var result = Numbers()
        var i = 0
        while i < c.count {
            if isArabic(c[i]) || kanjiDigits[c[i]] != nil || smallUnits[c[i]] != nil || bigUnits[c[i]] != nil {
                let (amount, next, hasArabic) = readNumber(c, from: i)
                let value = sign(c, before: i) + amount + percent(c, at: next)
                if hasArabic {
                    result.arabic.insert(value)
                } else {
                    // 「マイナス三」「五パーセント」のように、符号や単位があれば 1 文字でも数
                    let isClear = next - i >= 2 || (next < c.count && counters.contains(c[next])) || value != amount
                    if value == "1" {
                        result.loose.insert(value)
                        if isClear { result.hasClearOne = true }
                    } else if isClear {
                        result.written.insert(value)
                    } else {
                        result.loose.insert(value)
                    }
                }
                i = max(next, i + 1)
            } else if isLatin(c[i]) {
                var j = i
                while j < c.count, isLatin(c[j]) { j += 1 }
                // 英語の数の言葉(three hundred)。続く数の言葉は 1 つの数として読む
                if englishValues[String(c[i..<j])] != nil {
                    let (amount, next) = readEnglish(c, from: i)
                    let value = sign(c, before: i) + amount + percent(c, at: next)
                    if value == "1" { result.loose.insert(value) } else { result.written.insert(value) }
                    i = max(next, j)
                } else {
                    i = j
                    // 「iPhone17」の 17 は、次の回で読む
                }
            } else {
                i += 1
            }
        }
        return result
    }

    private static let kanjiDigits: [Character: Int] = [
        "〇": 0, "零": 0, "一": 1, "二": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9,
    ]
    private static let smallUnits: [Character: Double] = ["十": 10, "百": 100, "千": 1000]
    private static let bigUnits: [Character: Double] = ["万": 10_000, "億": 100_000_000, "兆": 1_000_000_000_000]
    /// 漢数字 1 文字の後ろにこれが付いていれば、数とみる
    private static let counters: Set<Character> = Set(
        "円時分秒日月年週回人名個本枚杯匹台階番度倍歳才割点件軒店組冊着足皿品席位代通話つヶヵカケ箇丁号棟泊食膳切玉束袋箱缶瓶粒滴世%")

    /// 数の前の「-」「マイナス」「氷点下」(「3-4人」「10時-18時」「A-5」「twenty-five」のような、つなぎの「-」は数えない)
    private static func sign(_ c: [Character], before index: Int) -> String {
        for word in ["マイナス", "氷点下", "minus ", "negative "] where index >= word.count && String(c[(index - word.count)..<index]) == word {
            return "-"
        }
        guard index > 0, "-−–".contains(c[index - 1]) else { return "" }
        guard index >= 2 else { return "-" }
        let before = c[index - 2]
        if isArabic(before) || isLatin(before) { return "" }
        // 「10時-18時」。「気温-5度」の「温」のように、数の後ろの単位でないときは符号
        return index >= 3 && counters.contains(before) && isDigit(c[index - 3]) ? "" : "-"
    }

    private static func isDigit(_ c: Character) -> Bool {
        isArabic(c) || kanjiDigits[c] != nil || smallUnits[c] != nil || bigUnits[c] != nil
    }

    /// 数の後ろの「%」「パーセント」
    private static func percent(_ c: [Character], at index: Int) -> String {
        guard index < c.count else { return "" }
        if c[index] == "%" { return "%" }
        for word in ["パーセント", " percent"] where index + word.count <= c.count && String(c[index..<(index + word.count)]) == word {
            return "%"
        }
        return ""
    }

    private static func isArabic(_ c: Character) -> Bool { ("0"..."9").contains(c) }
    private static func isLatin(_ c: Character) -> Bool { ("a"..."z").contains(c) }

    /// 数を 1 つ読む。算用数字のけた区切りは外し、「2万5千」のような書き方は計算する
    private static func readNumber(_ c: [Character], from start: Int) -> (value: String, next: Int, hasArabic: Bool) {
        var i = start
        var hasArabic = false
        var hasUnit = false
        /// 単位の無い書き方(1800・二〇二六)の、書いてある通りの数字
        var literal = ""
        var total = 0.0
        var section = 0.0
        var current: Double?
        while i < c.count {
            if isArabic(c[i]) {
                var digits = ""
                while i < c.count {
                    if isArabic(c[i]) {
                        digits.append(c[i])
                        i += 1
                    } else if c[i] == ",", isThousandsComma(c, at: i) {
                        i += 1
                    } else if c[i] == ".", i + 1 < c.count, isArabic(c[i + 1]) {
                        digits.append(".")
                        i += 1
                    } else {
                        break
                    }
                }
                hasArabic = true
                literal += digits
                current = Double(digits) ?? 0
            } else if let digit = kanjiDigits[c[i]] {
                literal += String(digit)
                current = (current ?? 0) * 10 + Double(digit)
                i += 1
            } else if let unit = smallUnits[c[i]] {
                hasUnit = true
                section += (current ?? 1) * unit
                current = nil
                i += 1
            } else if let unit = bigUnits[c[i]] {
                hasUnit = true
                let amount = section + (current ?? 0)
                total += (amount == 0 ? 1 : amount) * unit
                section = 0
                current = nil
                i += 1
            } else {
                break
            }
        }
        guard hasUnit else { return (literal, i, hasArabic) }
        return (written(total + section + (current ?? 0)), i, hasArabic)
    }

    /// けた区切りの「,」か(後ろに数字がちょうど 3 つ)。「1,2,3」は 3 つの数
    private static func isThousandsComma(_ c: [Character], at index: Int) -> Bool {
        guard index > 0, isArabic(c[index - 1]), index + 3 < c.count,
              c[(index + 1)...(index + 3)].allSatisfy(isArabic) else { return false }
        return index + 4 >= c.count || !isArabic(c[index + 4])
    }

    private static func written(_ value: Double) -> String {
        value == value.rounded() && abs(value) < 9e15 ? String(Int64(value)) : String(value)
    }

    private static let englishValues: [String: Double] = [
        "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
        "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16, "seventeen": 17,
        "eighteen": 18, "nineteen": 19, "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70,
        "eighty": 80, "ninety": 90, "hundred": 100, "thousand": 1000, "million": 1_000_000,
    ]

    /// 英語の数の言葉を続くだけ読む(three hundred → 300、twenty-five → 25)
    private static func readEnglish(_ c: [Character], from start: Int) -> (value: String, next: Int) {
        var i = start
        var end = start
        var total = 0.0
        var current = 0.0
        while i < c.count, isLatin(c[i]) {
            var j = i
            while j < c.count, isLatin(c[j]) { j += 1 }
            guard let value = englishValues[String(c[i..<j])] else { break }
            if value == 100 {
                current = max(1, current) * 100
            } else if value >= 1000 {
                total += max(1, current) * value
                current = 0
            } else {
                current += value
            }
            end = j
            guard j + 1 < c.count, c[j] == " " || c[j] == "-" else { break }
            i = j + 1
        }
        return (written(total + current), end)
    }

    // MARK: - 打ち消し

    /// 打ち消しの数。同じ言葉の打ち消しは 1 つに数える(「行かない、行かないよ」→「行かないよ」は変わっていない)。
    /// 比べるために数えるもので、「少ない」のように打ち消しでない「ない」も数える(両方の文で同じに数えるので困らない)
    static func negations(in text: String) -> Int {
        let raw = Array(withoutApologies(text.precomposedStringWithCompatibilityMapping.lowercased()))
        let c = raw.map(hiragana)
        var found: Set<String> = []

        func has(_ word: String, at i: Int) -> Bool {
            let letters = Array(word)
            guard i + letters.count <= c.count else { return false }
            for k in letters.indices where c[i + k] != letters[k] { return false }
            return true
        }
        func isLetter(_ i: Int) -> Bool { c.indices.contains(i) && (c[i].isLetter || c[i].isNumber || c[i] == "ー") }
        /// 打ち消された言葉の終わり 2 文字(「行かない」→「行か」)
        func stem(before i: Int) -> String {
            var k = i
            while k > 0, i - k < 2, isLetter(k - 1) { k -= 1 }
            return String(c[k..<i])
        }
        func isKanji(_ i: Int) -> Bool {
            guard raw.indices.contains(i), let scalar = raw[i].unicodeScalars.first else { return false }
            return (0x4E00...0x9FFF).contains(scalar.value) || raw[i] == "々"
        }
        func isKatakana(_ i: Int) -> Bool {
            guard raw.indices.contains(i), let scalar = raw[i].unicodeScalars.first else { return false }
            return (0x30A1...0x30FC).contains(scalar.value)
        }
        func follows(_ rows: Set<Character>, _ i: Int) -> Bool { i > 0 && rows.contains(c[i - 1]) }
        /// 言葉の頭か(前が文字でない)
        func startsWord(_ i: Int) -> Bool { !isLetter(i - 1) }

        var i = 0
        while i < c.count {
            // 英語
            if ("a"..."z").contains(c[i]) {
                var j = i
                while j < c.count, ("a"..."z").contains(c[j]) || (c[j] == "'" && j > i) { j += 1 }
                noteEnglish(String(c[i..<j]), previous: previousWord(c, before: i), next: nextWord(c, after: j), in: &found)
                i = j
                continue
            }
            var length = 0
            if has("んない", at: i) || has("んなかっ", at: i) || has("んなく", at: i) {
                // 「わかんない」(「ん」と「ない」で 2 つに数えない)
                length = 3
            } else if has("なかっ", at: i) || has("なけれ", at: i) || has("なきゃ", at: i) || has("ません", at: i)
                        || has("無かっ", at: i) || has("無けれ", at: i) {
                length = 3
            } else if has("なく", at: i) || has("無い", at: i) || has("無く", at: i) || has("無し", at: i) {
                length = 2
            } else if has("ない", at: i), !(i + 2 < c.count && "てた".contains(c[i + 2])) {
                // 「ないて」「ないた」は泣いて・泣いた
                length = 2
            } else if has("なし", at: i), isKanji(i - 1) || isKatakana(i - 1) {
                // 「予約なし」。「はなし」(話)は数えない
                length = 2
            } else if has("ずに", at: i), follows(aRow, i) || follows(eRow, i) || isKanji(i - 1) {
                length = 2
            } else if has("へん", at: i), follows(aRow, i) || follows(eRow, i) || isKanji(i - 1) {
                // 関西の言い方(行かへん・食べへん・見えへん)
                length = 2
            } else if has("ひん", at: i), follows(iRow, i) || follows(eRow, i) {
                // できひん・せえひん
                length = 2
            } else if c[i] == "ん", follows(nBefore, i), isLetter(i - 2), endsWithN(c, at: i) {
                // 行かん・知らん・わからん
                length = 1
            } else if has("できん", at: i), endsWithN(c, at: i + 2) {
                found.insert("でき")
                i += 3
                continue
            } else if has("ねえ", at: i) || has("ねー", at: i) || has("ねぇ", at: i), follows(neBefore, i) {
                // 行かねえ・知らねー・じゃねえ
                length = 2
            }
            if length > 0 {
                found.insert(stem(before: i))
                i += length
                continue
            }
            // 返事の打ち消し(「うん」と「ううん」は反対の意味)
            if startsWord(i) {
                if has("ううん", at: i), !isLetter(i + 3) {
                    found.insert("*ううん")
                    i += 3
                    continue
                }
                if has("いいえ", at: i), !isLetter(i + 3) {
                    found.insert("*いいえ")
                    i += 3
                    continue
                }
                if has("いや", at: i), !isLetter(i + 2) {
                    found.insert("*いや")
                    i += 2
                    continue
                }
            }
            i += 1
        }
        return found.count
    }

    private static let aRow = Set("あかさたなはまやらわがざだばぱゃ")
    private static let iRow = Set("いきしちにひみりぎじびぴ")
    private static let eRow = Set("えけせてねへめれげぜでべぺ")
    /// 「ん」で打ち消す言葉の、「ん」の前の字(「さん」「たん」「なん」「はん」は、打ち消しでないことが多いので入れない)
    private static let nBefore = Set("からまばわが")
    private static let neBefore = Set("からまわがばゃ")

    /// 「行かん」の「ん」で言葉が終わっているか(後ろに文字が無いか、終わりに付く言葉が続く)
    private static func endsWithN(_ c: [Character], at index: Int) -> Bool {
        guard index + 1 < c.count else { return true }
        let next = c[index + 1]
        if !next.isLetter { return true }
        return "とのでかよわしやねけっほ".contains(next)
    }

    /// おわびの決まり文句の「ません」は打ち消しではない
    private static func withoutApologies(_ text: String) -> String {
        var result = text
        for phrase in ["すみません", "すいません", "済みません", "申し訳ありません", "申し訳ございません"] {
            result = result.replacingOccurrences(of: phrase, with: " ")
        }
        return result.replacingOccurrences(of: "’", with: "'")
    }

    /// カタカナをひらがなにする(「ナイ」「アカン」も同じに数える)
    static func hiragana(_ c: Character) -> Character {
        guard let scalar = c.unicodeScalars.first, c.unicodeScalars.count == 1,
              (0x30A1...0x30F6).contains(scalar.value), let folded = Unicode.Scalar(scalar.value - 0x60) else { return c }
        return Character(folded)
    }

    private static func previousWord(_ c: [Character], before index: Int) -> String {
        var end = index
        while end > 0, c[end - 1] == " " { end -= 1 }
        var start = end
        while start > 0, ("a"..."z").contains(c[start - 1]) || c[start - 1] == "'" { start -= 1 }
        return String(c[start..<end])
    }

    private static func nextWord(_ c: [Character], after index: Int) -> String {
        var start = index
        while start < c.count, c[start] == " " { start += 1 }
        var end = start
        while end < c.count, ("a"..."z").contains(c[end]) || c[end] == "'" { end += 1 }
        return String(c[start..<end])
    }

    private static func noteEnglish(_ word: String, previous: String, next: String, in found: inout Set<String>) {
        switch word {
        case "not": found.insert("not:" + previous)
        case "cannot": found.insert("not:can")
        case "no", "never", "without", "nor", "neither": found.insert(word + ":" + next)
        case "none", "nobody", "nothing", "nowhere": found.insert(word)
        default:
            guard word.hasSuffix("n't") else { return }
            // can't → can、won't → will、don't → do
            let base = String(word.dropLast(3))
            found.insert("not:" + (["ca": "can", "wo": "will", "sha": "shall"][base] ?? base))
        }
    }

    // MARK: - 短い言葉

    /// 3 文字以下の短い字幕の直しが、同じ言葉の直しか(「こばは」→「こんばんは」、「いく」→「行く」)。
    /// 短い文は、文字の重なりの度合いでは見分けられない。before・after は記号と空白を除いた文字、
    /// sameReading は読みが同じか(漢字・かなの書き方の違い)
    static func isSameShortText(_ before: [Character], _ after: [Character], sameReading: () -> Bool) -> Bool {
        if before.isEmpty || before == after { return true }
        return isContained(before, in: after) || isContained(after, in: before) || sameReading()
    }

    /// part の文字が、whole の中に同じ順で全部あるか
    private static func isContained(_ part: [Character], in whole: [Character]) -> Bool {
        guard !part.isEmpty else { return false }
        var k = 0
        for character in whole where character == part[k] {
            k += 1
            if k == part.count { return true }
        }
        return false
    }

    // MARK: - 終わりの印

    /// 問いかけ・驚きの終わり(？ ！)を AI が「。」にしたり消したりしていたら、元の印に戻す
    /// (「ここ入る？」→「ここ入る。」では、問いかけが言い切りに変わる)
    static func restoringEnding(original: String, candidate: String) -> String {
        let marks = trailingMarks(original)
        guard !marks.isEmpty, trailingMarks(candidate).isEmpty else { return candidate }
        var body = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = body.last, "。．.、,，".contains(last) { body.removeLast() }
        return body.isEmpty ? candidate : body + marks
    }

    /// 終わりの「？」「！」(無ければ空)
    static func trailingMarks(_ text: String) -> String {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(body.reversed().prefix { "？?！!‼⁉".contains($0) }.reversed())
    }
}
