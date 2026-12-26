import Foundation

// =====================================================================
// 文字起こしの言葉のうち、字幕から外してよいもの(言いよどみ・聞き手の相づち)と、残すものを分ける決まり
// (純粋関数。Foundation だけに依存。使うのは SubtitleSegmenter と FillerDetector)。
//
// 1.12.139 までは、単語が辞書にあれば、いつも消していた。そのため次のような、意味のある言葉も消えていた:
//   - 「あの店」の「あの」、「ええ天気やな」の「ええ」、「行くんです」の「ん」、「なんか食べる？」の「なんか」
//   - 問いかけへの返事の「うん」「ううん」、「うん！」「へえ！」のような驚きの声
//   - わざと 2 回言った「待って！待って！」の 1 回目
//   - 「ここに、にんじん」の「に」(次の言葉の頭と同じ字なので、言いかけとみなしていた)
// 前後の言葉と間を見て、言いよどみとはっきりわかるときだけ外す。迷うときは残す
// =====================================================================

enum SpokenWordRules {

    /// 言葉の前後の様子
    struct Place {
        /// 節の先頭(前に読点・句点か、0.3 秒より長い間がある)
        var clauseStart = false
        /// 直後に読点・句点か、0.3 秒より長い間がある(最後の言葉も)
        var pauseAfter = false
        /// 直後に読点・句点がある
        var markAfter = false
        /// 続く言葉(記号を除いて、いくつかつないだもの)
        var next = ""
        /// 続く言葉が、はっきりした言いよどみ(「えーと」など)
        var fillerFollows = false
    }

    // MARK: - ふつうの言葉にもなる言いよどみ

    /// 「あの」「その」「まあ」「なんか」など、ふつうの言葉にもなるもの
    static let ambiguous: Set<String> = [
        "あの", "その", "この", "まあ", "まぁ", "まー", "まあその", "ええ", "ん", "えっ", "あのさ", "あのね",
        "なんか", "なんて言うか", "なんていうか", "何て言うか",
    ]

    /// この場所では、言いよどみとして外してよいか(「！」「？」で終わるものは、呼ぶ側で残す)
    static func isHesitation(_ word: String, _ place: Place) -> Bool {
        if place.fillerFollows { return true }
        switch word {
        case "あの":
            // 「あの、」と、「あの今日は」のように後ろの言葉を指していないもの。「あの店」「あの日」は残す
            return place.pauseAfter || startsWithFollower(place.next) || hasPrefix(place.next, soFollowers)
        case "その":
            return place.markAfter || (place.clauseStart && (place.pauseAfter || startsWithFollower(place.next)))
        case "この":
            // 「この…お店」と間をおいて言うことも多いので、読点があるときだけ
            return place.markAfter
        case "まあその":
            return place.pauseAfter
        case "まあ", "まぁ", "まー":
            // 「まあいいか」「まあまあ」「まあね」は残す
            return place.clauseStart && (place.pauseAfter || startsWithFollower(place.next))
        case "ええ":
            // 「ええ天気」「ええやん」(関西の「いい」)と、「ええ、そうです」(返事)は残す
            guard place.clauseStart, !hasPrefix(place.next, agreements) else { return false }
            return place.pauseAfter || startsWithFollower(place.next)
        case "ん":
            // 「行くんです」が「行く」「ん」「です」に分かれて届くことがある
            return place.clauseStart && (place.pauseAfter || startsWithFollower(place.next))
        case "なんか":
            // 「なんか食べる？」「なんか変」は残す
            return place.clauseStart && (place.pauseAfter || startsWithFollower(place.next) || hasPrefix(place.next, ["すご", "めっちゃ", "めちゃ"]))
        case "なんて言うか", "なんていうか", "何て言うか":
            return place.clauseStart && place.pauseAfter
        default:
            // 「えっ」は驚きの声、「あのね」「あのさ」は呼びかけ
            return false
        }
    }

    /// 言いよどみの「あの」「まあ」「なんか」のすぐ後ろに来ることの多い言葉。
    /// 「あの私」「なんか今日は」のように、前の言葉がこれを指す・説明することはほとんど無い
    private static let followers: [String] = [
        "私", "わたし", "僕", "ぼく", "俺", "おれ", "皆さん", "みなさん", "みんな", "自分",
        "これ", "それ", "あれ", "ここ", "そこ", "あそこ", "こちら", "そちら", "この", "その", "あの",
        "今日", "本日", "明日", "昨日", "今", "いま", "最近", "さっき",
        "まず", "ちょっと", "もう", "まだ", "やっぱ", "たぶん", "多分", "本当に", "ほんとに", "ほんまに", "実は", "じつは", "とりあえず",
        "一応", "全然", "絶対", "もし", "なんか", "まあ",
        "でも", "だから", "なので", "じゃあ", "それで", "そしたら",
        "なに", "何", "なんで", "どう", "どこ", "誰", "だれ",
        "すみません", "すいません", "ごめん", "お願い", "よろしく", "ありがとう",
    ]
    /// followers で始まるが、別の言葉になるもの(「あのまずいお茶」「あのちょっとしたお店」)
    private static let notFollowers: [String] = ["まずい", "まずく", "まずか", "ちょっとし", "もうけ", "もうす", "今の", "いまの", "今ま", "それな", "どうぶつ", "何人", "何回"]
    /// 「あの」の後ろだけ。「まあそうだね」「なんかそういう」は残す
    private static let soFollowers: [String] = ["そういう", "そうです", "そうだ", "そうなん"]
    /// 「ええ」が返事のときに続く言葉
    private static let agreements: [String] = ["そう", "はい", "もちろん", "そのとおり", "その通り", "大丈夫", "だいじょうぶ", "いい", "お願い"]

    private static func startsWithFollower(_ next: String) -> Bool {
        hasPrefix(next, followers) && !hasPrefix(next, notFollowers)
    }

    private static func hasPrefix(_ text: String, _ words: [String]) -> Bool {
        !text.isEmpty && words.contains { text.hasPrefix($0) }
    }

    // MARK: - 返事

    /// 返事の言葉(ひらがな。SubtitleSegmenter.backchannelKey の形)
    private static let answers: [String] = ["ううん", "いいえ", "うん", "はーい", "はい", "ええ", "いや", "いえ", "おう", "そう"]

    /// 返事だけでできているか(「うん」「ううん」「はいはい」「いやいや」)
    static func isAnswer(_ key: String) -> Bool {
        var rest = Substring(key)
        // 「はいー」「うんっ」。途中を伸ばした「うーん」は、考えている声なので返事にしない
        while rest.count > 1, let last = rest.last, "っー".contains(last) { rest.removeLast() }
        guard !rest.isEmpty, rest.count <= 12 else { return false }
        while !rest.isEmpty {
            guard let word = answers.first(where: { rest.hasPrefix($0) }) else { return false }
            rest = rest.dropFirst(word.count)
        }
        return true
    }

    /// 続く言葉と合わせて 1 つの言い方になることの多い返事(「そうです」「ええよ」「いやだ」)
    private static let openAnswers: [String] = ["ええ", "いや", "いえ", "おう", "そう"]
    /// 間があっても openAnswers と 1 つの言い方になる言葉(「そう…だね」)。まるごと同じときだけ
    /// (頭の字だけで比べると、「いや。でもおいしそう」「ええ。なるほど」の返事まで、次の文につながってしまう)
    private static let openAnswerEndings: Set<String> = [
        "だ", "だよ", "だね", "だな", "だよね", "だった", "で", "じゃ", "なん", "なの", "か", "かな", "かも", "よ", "よね", "ね", "ねえ", "な", "さ",
        "し", "する", "した", "しよう", "や", "やで", "わ", "ん", "いっ",
    ]
    /// openAnswers と 1 つの言い方になる言葉の頭(「そう…思います」「そう…なんですよ」)
    private static let openAnswerHeads: [String] = [
        "思", "おもう", "おもっ", "おもいま", "言", "いう", "いった", "いって", "いわれ", "いわな", "です", "でし", "だよ", "だね", "だな",
        "なんです", "なんだよ", "なんだね", "なんや", "なのか", "なのよ", "なのね", "かもし", "かもね",
    ]

    /// 返事や、話し始めの言葉(「うん」「はい」)の後ろに、続く言葉と分ける「、」を付けてよいか。
    /// key: 返事の言葉(ひらがな)、next: 続く言葉(記号を除く)、gap: 間(秒)
    static func takesMark(_ key: String, next: String, gap: Double) -> Bool {
        // 「うんと」「はいって言った」
        if ["と", "って", "とか", "です", "でした"].contains(next) { return false }
        let end = key.trimmingCharacters(in: CharacterSet(charactersIn: "っー"))
        guard !end.hasSuffix("いいえ"), openAnswers.contains(where: { end.hasSuffix($0) }) else { return true }
        return gap >= 0.3 && !openAnswerEndings.contains(next) && !hasPrefix(next, openAnswerHeads)
    }

    /// 問いかけの後に、返事とみなす間(秒)
    static let answerWindow: Double = 5

    /// 問いかけで終わる文か(「ここ入る？」。音声認識が「？」を付けないときのために、「〜ますか」などの形も見る)
    static func asks(_ text: String) -> Bool {
        var body = Substring(text.trimmingCharacters(in: .whitespacesAndNewlines))
        while let last = body.last, "」』）)\"”’'】〕".contains(last) { body.removeLast() }
        guard let last = body.last else { return false }
        if "？?⁉".contains(last) { return true }
        // 「！？」「?!」の順のとき
        if "！!‼".contains(last) { return body.dropLast().last.map { "？?".contains($0) } ?? false }
        while let end = body.last, "。．.".contains(end) { body.removeLast() }
        return ["ますか", "ですか", "ましたか", "ませんか", "でしたか", "でしょうか", "ましょうか"].contains { body.hasSuffix($0) }
    }

    /// 「ううん」が、打ち消しの返事ではなく、考えている声(うーん)のときに続く言葉
    private static let wondering: [String] = [
        "どうしよう", "どうし", "どうだろ", "どうかな", "なんだろ", "何だろ", "なんて", "何て", "なんか", "難し", "むずかし", "迷", "悩", "わから", "分から",
    ]

    static func isWondering(next: String) -> Bool { hasPrefix(next, wondering) }

    // MARK: - 同じ言葉の繰り返し

    /// 続けて 2 回言うと、言い直しになる言葉(助詞・指し示す言葉・人の呼び方)。
    /// これ以外の「もっともっと」「来た来た」「早く早く」「待って待って」は、わざと 2 回言っている
    private static let stumbles: Set<String> = [
        "は", "が", "を", "に", "の", "で", "と", "も", "へ", "や", "て", "から", "まで", "って", "には", "では", "とは", "とか", "けど", "ので",
        "この", "その", "あの", "これ", "それ", "あれ", "ここ", "そこ", "あそこ", "こう", "そういう", "こういう",
        "私", "わたし", "僕", "ぼく", "俺", "おれ", "今日", "明日", "昨日", "今", "いま", "なんか", "です", "ます",
    ]
    /// 読点を付けて繰り返したら、言い直しになる英語(「I, I think」「the, the shop」)。文の終わりには来ない言葉だけ
    /// (「I got it, it works」「thank you, you guys are great」の it・you は、前の文の終わりの言葉なので消さない)。
    /// これ以外の「an old, old house」は、わざと繰り返している
    private static let stumblesEnglish: Set<String> = [
        "i", "i'm", "i'll", "i've", "i'd", "it's", "that's", "there's", "let's", "we're", "we'll", "they're", "you're", "he's", "she's",
        "the", "a", "an", "we", "he", "she", "they", "my", "your", "our", "their", "and", "but", "or", "if", "because",
    ]
    private static let repeatedEnglish: Set<String> = [
        "had", "very", "really", "so", "no", "yes", "yeah", "yep", "nope", "ok", "okay", "go", "bye", "wait", "stop", "please", "wow", "hey", "hi",
        "hello", "never", "always", "again", "more", "much", "many", "far", "long", "right", "well", "there", "now", "good", "nice", "ha", "knock",
        "come", "run", "look", "blah", "yum", "choo", "night", "too",
    ]

    /// 同じ言葉が続いたとき、前のものを言い直しとして外してよいか。
    /// previous: 前の言葉(記号付き)、word: 記号を除いた言葉(英語は小文字)、gap: 間(秒)
    static func isRepeatedByMistake(previous: String, word: String, gap: Double, isJapanese: Bool) -> Bool {
        let last = previous.trimmingCharacters(in: .whitespacesAndNewlines).last
        // 「待って！待って！」「はい。はい。」は、わざと言っている
        if let last, "。．.！!？?‼⁉…".contains(last) { return false }
        let hasMark = last.map { "、,，っッー-—–".contains($0) } ?? false
        guard isJapanese else {
            if repeatedEnglish.contains(word) { return false }
            return !hasMark || last == "-" || stumblesEnglish.contains(word.replacingOccurrences(of: "’", with: "'"))
        }
        if word.count == 1 {
            // 「パパ」「たたく」が 1 文字ずつ届くことがある(間が無い)
            return hasMark || gap >= 0.15
        }
        return stumbles.contains(word)
    }

    // MARK: - 言いかけ

    /// 1 文字の助詞や、よく使う短い言葉(次の言葉の頭と同じ字でも、言いかけではない)
    private static let shortWords: Set<String> = [
        "は", "が", "を", "に", "の", "で", "と", "も", "へ", "や", "か", "な", "ね", "よ", "さ", "し", "て", "た", "だ", "お", "ご", "あ", "え", "い",
        "もう", "その", "この", "あの", "また", "まだ", "いま", "よく", "いい", "あと", "ここ", "そこ", "これ", "それ", "どう", "あっ", "えっ", "わあ", "ああ",
        "うん", "はい", "ほら", "ねえ", "すぐ", "ただ", "いや", "おい", "やば", "なん", "そう", "こう",
    ]

    /// 短い言葉(2 文字まで)が、次の言葉の言いかけか(「わ、わたし」「き、きのう」「I- I'm」)。
    /// previousStartsClause: 前の言葉が節の先頭にあった(文の途中の「に」「が」は助詞)
    static func isFalseStart(previous: String, previousCore: String, next: String, gap: Double,
                             previousStartsClause: Bool, isJapanese: Bool) -> Bool {
        guard let last = previous.trimmingCharacters(in: .whitespacesAndNewlines).last else { return false }
        guard isJapanese else {
            if last == "-" { return true }
            // 「so, some」「no, nothing」「I got it, it's great」「plan B, but」は言いかけではない。「I, I'm」「we, we're」だけ
            return last == "," && stumblesEnglish.contains(previousCore)
                && (previousCore.count == 1 || next.hasPrefix(previousCore + "'") || next.hasPrefix(previousCore + "’"))
        }
        if "。．.！!？?‼⁉…".contains(last) { return false }
        if "っッ".contains(last) || last == "ー" { return !shortWords.contains(previousCore) }
        if last == "、" || last == "," {
            // 「に、にんじん」は、文の途中なら「ここに、にんじん」
            return previousStartsClause ? (previousCore.count == 1 || !shortWords.contains(previousCore)) : !shortWords.contains(previousCore)
        }
        // 印が無いとき: 節の先頭の 1 文字だけ(「ここに|にんじん」「私が|がんばる」「と|とても」は残す)
        return gap < 0.2 && previousStartsClause && previousCore.count == 1 && !shortWords.contains(previousCore)
    }

    /// 1 つの単語の中の言い直し(「わ、わたし」「I-I」)で、前の部分を外してよいか
    static func isInnerFalseStart(head: String, tail: String, isJapanese: Bool) -> Bool {
        if isJapanese {
            return head.count == 1 || !shortWords.contains(head)
        }
        let first = head.lowercased()
        // 「re-read」「co-host」はそういう言葉、「so-so」「no-no」はわざと
        if ["re", "co"].contains(first) { return false }
        return first == "i" || !repeatedEnglish.contains(first)
    }
}
