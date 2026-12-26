import Foundation

// =====================================================================
// 話した言葉から、言い直しと言いよどみを見つける(おまかせ編集。言葉は SpokenReader が端末の中で読む)。
//
//   - 言葉(音声認識の時刻つき)と音のない所(HighlightAnalyzer.quietRuns)を合わせ、話を「ひと息」ごとに分ける
//   - 言いよどみ : ひと息がまるごと「えー」「えっと」「あのー」などだけの所
//   - 言い直し   : 1) 「間違えた」「ごめんなさい」「もう一回」などのすぐあとに、同じ出だしから話し直した所
//                  2) 言いかけて間をあけ、すぐ同じ出だしから話し直した所
//   - 切れ目は、いつも音のない所に置く。次の言葉にくっついた「えー」は、切ると言葉が欠けるのでそのままにする
//   - 迷ったら切らない。わざと 2 回言う言葉・あいさつ・呼びかけ・言い終えた文は残す
//   - 切ってよいか決めきれない所(「何だっけ」と言葉を探して話し直した所など)は doubts で別に返す。
//     結果の画面で、利用者に「外す」「そのまま」を選んでもらう(おもしろくて残したい人もいるため)
//
// 時刻はすべて元素材の秒。動画も音声も読まないので、例文だけで確かめられる(Tests/AutoEdit/SpokenTidyTests.swift)。
// =====================================================================

enum SpokenTidy {

    /// 切ってよい所 1 つ(元素材の秒)
    struct Drop: Equatable {
        enum Kind: Equatable {
            /// 言い直しの前の回(「間違えた」「ごめんなさい」などの断りも含む)
            case retake
            /// 言いよどみだけのひと息
            case filler
        }
        /// 前の音の終わり(無ければ素材の始まり)
        var before: Double
        /// 切る音の始まりと終わり
        var start: Double
        var end: Double
        /// 次の音の始まり(無ければ素材の終わり)
        var after: Double
        var kind: Kind
        /// 切る言葉
        var text: String = ""
    }

    struct Options: Equatable {
        var retakes = true
        var fillers = true
        /// 言い直しを切る強さ(VM3Retake.level。-1 控えめ・0 標準・1 強め)
        var level = 0

        var isEnabled: Bool { retakes || fillers }
    }

    /// 切ってよいか決めきれない所 1 つ(元素材の秒)。外すときは start の前の間から after まで
    struct Doubt: Equatable {
        enum Kind: String, Codable, CaseIterable {
            /// 言葉を探しながら話して、同じ出だしに戻った所(戻る前の回)
            case again
            /// 言葉を探しているだけの所
            case search
            /// 言い直しかもしれない所
            case retake
        }
        var kind: Kind
        /// 前の音の終わり(無ければ素材の始まり)
        var before: Double
        var start: Double
        var end: Double
        /// 次の音の始まり
        var after: Double
        var text: String = ""
        /// 外すと短くなる長さ(秒)
        var length: Double { after - start }
    }

    /// 音のない所で区切った、ひと息の話
    struct Phrase: Equatable {
        var start: Double
        var end: Double
        var text: String
        /// 音のうち、言葉の時刻がかかっている割合(0...1)
        var covered: Double
        /// 最初の言葉(normalized の形)
        var lead: String = ""
    }

    // MARK: - 決まり(秒)

    /// これ以上の音のない所で、ひと息を区切る
    private static let minQuiet = 0.1
    /// これより短い音のない所は、1 つの言葉が両側へはみ出していれば区切らない(「っ」などの小さな途切れ)
    private static let sureQuiet = 0.35
    /// 言い直し・言いよどみのまわりの間は、これより長いと別の話とみなす
    private static let maxPause = 2.5
    /// 長さを比べるときの遊び(計算の誤差でどちらにも転ばないように)
    private static let slack = 0.001

    // MARK: - 言葉の一覧(normalized の形で比べる)

    /// それだけなら言いよどみとみてよい言葉
    private static let sureFillers: Set<String> = [
        "えー", "えーと", "えーっと", "えっと", "えっとー", "えと", "ええと", "ええっと", "えーとー", "えーっとー",
        "あのー", "あのう", "あーのー", "うーん", "うーんと", "うんと", "うーんとー", "んー", "んーと", "んと", "んーっと", "そのー",
        "um", "umm", "uhm", "uh", "uhh", "er", "erm"
    ]
    /// ふつうの言葉にもなる言いよどみ(前後に十分な間があるときだけ)
    private static let softFillers: Set<String> = ["あの"]
    /// 驚いた声・味わう声にもなる言いよどみ(次の言葉が感想なら残す)
    private static let voices: Set<String> = ["えー", "うーん", "んー"]
    private static let reactions: [String] = [
        "おいし", "美味", "うま", "旨", "最高", "やば", "ヤバ", "すご", "凄", "いい", "良い", "かわい", "可愛", "きれい", "綺麗",
        "気持ち", "あま", "甘", "から", "辛", "しあわせ", "幸せ", "たまら", "ほんと", "本当", "まじ", "マジ", "うそ", "嘘", "なんで", "やだ", "いや"
    ]
    /// 出だしを比べる前に外す言葉(長いものから)
    private static let leadingFillers: [String] = [
        "えーっと", "えーと", "ええっと", "えっと", "ええと", "うーんと", "うんと", "あのー", "あのう", "そのー", "うーん", "んーと",
        "えー", "んー", "あの", "その", "まあ", "まぁ", "なんか"
    ]
    /// わざと 2 回言うことの多い言葉・返事・あいさつ・かけ声(2 回続けて言っても、言い直しではない)
    private static let onPurpose: Set<String> = [
        "はい", "うん", "ううん", "ええ", "そう", "なるほど", "へえ", "へー", "ほう", "ほー", "おお", "おー", "わあ", "わー", "うわあ", "うわー",
        "ああ", "あー", "あっ", "あ", "え", "えっ", "すごい", "すげえ", "すごいね", "やばい", "やば", "うまい", "おいしい", "美味しい",
        "かわいい", "きれい", "綺麗", "いいね", "いい", "よし", "よいしょ", "せーの", "ほんと", "ほんとに", "本当", "本当に",
        "まじ", "まじで", "マジ", "マジで", "やった", "ね", "ねえ", "ねー", "待って", "ちょっと待って", "頑張れ", "がんばれ", "もっと", "もう",
        "どうぞ", "お願い", "おねがい", "いや", "いやいや", "だめ", "ダメ", "ほら", "おいで", "行け", "いけ", "早く", "はやく", "すごく", "とても",
        "めっちゃ", "めちゃくちゃ", "超", "ずっと", "絶対", "絶対に", "どんどん", "だんだん", "ゆっくり", "いっぱい", "たくさん",
        "大丈夫", "だいじょうぶ", "痛い", "いたい", "怖い", "こわい", "ちょっと", "ちょっとだけ", "もうちょっと", "まだ",
        "ワンツー", "ワンツースリー", "いちに", "いちにさん", "一二", "一二三", "なんで", "どこ", "だれ", "誰", "何", "なに",
        "でも", "でもね", "じゃあ", "じゃ", "それで", "そして", "あと", "で",
        "こんにちは", "こんばんは", "おはよう", "おはようございます", "ありがとう", "ありがとうございます", "いただきます",
        "ごちそうさま", "ごちそうさまでした", "お疲れ様", "お疲れ様です", "お疲れ様でした", "おつかれさま", "おつかれさまです",
        "よろしくお願いします", "よろしくおねがいします", "すみません", "すいません", "ごめんなさい", "ごめん",
        "おめでとう", "おめでとうございます", "ただいま", "おかえり", "いらっしゃいませ", "さようなら", "またね", "バイバイ", "じゃあね",
        "かんぱい", "乾杯"
    ]
    private static let onPurposeEnglish: Set<String> = [
        "yeah", "yes", "no", "ok", "okay", "wow", "oh", "ah", "right", "so", "well", "please", "go", "come", "on", "here",
        "thank", "you", "thanks", "hello", "hi", "hey", "good", "great", "nice", "really", "very", "again", "more", "wait", "stop",
        "look", "never", "always", "sorry", "bye", "boy", "girl", "one", "two", "three", "four", "guys", "morning", "night"
    ]
    /// 言い直しのはっきりした合図
    private static let clearCues: [String] = [
        "言い直", "いい直", "言いなお", "やり直", "やりなお", "間違え", "まちがえ", "間違い", "噛んだ", "噛んじゃ", "噛みま", "かんじゃ",
        "今のなし", "いまのなし", "撮り直", "とりなお", "startover", "startagain", "taketwo", "scratchthat", "trythatagain", "dothatagain"
    ]
    /// 合図のことも、ふつうの言葉のこともあるもの
    private static let softCues: [String] = [
        "ごめんなさい", "ごめん", "すみません", "すいません", "失礼しました", "もう一回", "もう一度", "もっかい", "sorry", "onemoretime"
    ]
    /// おわびの合図(「もう一回」は、体操の声かけなどでも使うので入れない)
    private static let apologies: Set<String> = ["ごめんなさい", "ごめん", "すみません", "すいません", "失礼しました", "sorry"]
    /// 前の言葉に続く助詞(ひと息の最初の言葉がこれなら、前のひと息は終わっていない)
    private static let attached: Set<String> = [
        "が", "を", "に", "は", "の", "で", "と", "も", "へ", "から", "まで", "って", "には", "では", "とは", "での", "との", "からの", "までの"
    ]
    /// 言葉を探している印(長いものから)
    private static let searching: [String] = ([
        "なんだっけ", "何だっけ", "なんだったっけ", "何だったっけ", "なんていうんだっけ", "何ていうんだっけ", "なんて言うんだっけ", "何て言うんだっけ",
        "なんていうんだろう", "何ていうんだろう", "なんて言うんだろう", "何て言うんだろう", "なんていうの", "何ていうの", "なんて言うの", "何て言うの",
        "なんて言えば", "なんていえば", "何て言えば", "何ていえば", "思い出せない", "出てこない", "出てこなく", "でてこない", "ど忘れ", "忘れちゃった", "わすれちゃった",
        "whatsitcalled", "whatdoyoucallit", "whatwasit", "whatsthename", "howdoyousay", "icantremember", "iforgot"
    ] as [String]).sorted { $0.count != $1.count ? $0.count > $1.count : $0 < $1 }
    /// 言いかけで終わる形(助詞は isOpen)
    private static let openEndings: [String] = ["から", "まで", "けど", "って", "ので", "とか", "たら", "より", "など"]
    /// この字で終わっていれば、言い終えているかもしれない(「食べる」「だよ」など)
    private static let finishedLast: Set<Character> = Set("うくすつぬふむゆるぐずづぶぷねよなさぞぜわかいだけんって")
    /// 言いかけのすぐ後ろに続くことの多い助詞
    private static let particles: Set<Character> = Set("はがをにでへもとのや")
    private static let digits: Set<Character> = Set("0123456789一二三四五六七八九十百千万")

    private static let englishFillers: Set<String> = ["um", "umm", "uhm", "uh", "uhh", "er", "erm"]
    private static let englishLinks: Set<String> = englishFillers.union(["so", "and", "but", "well", "okay", "ok", "like"])
    private static let englishOpen: Set<String> = Set("""
        the a an to of in on at for with and is are was were am i we he she it they you my your our his her their \
        this that these those so because but or i'm we're it's that's there's you're they're i'll we'll i've we've \
        going gonna want will would can could should be been have has had do does did not very really about from into \
        if when as than think mean guess know just also
        """.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init))

    // MARK: - 見つける

    /// words: 認識した言葉(元素材の秒)。quiet: 音のない所。lower〜upper: 使う範囲。始まりの順に返す(重ならない)
    static func find(words: [TimedToken], quiet: [ClosedRange<Double>], lower: Double, upper: Double,
                     options: Options = Options()) -> [Drop] {
        guard upper > lower, options.isEnabled else { return [] }
        let list = phrases(words: words, quiet: quiet, lower: lower, upper: upper)
        guard list.count >= 2 else { return [] }
        var search = Search(phrases: list, lower: lower, upper: upper, level: options.level)
        if options.retakes {
            search.findRestartsAfterCue()
            search.findRestarts()
        }
        if options.fillers { search.findFillers() }
        return search.drops()
    }

    /// 言葉を、音のない所で区切ったひと息ごとにまとめる(言葉の無い、ごく短い音は除く)
    static func phrases(words: [TimedToken], quiet: [ClosedRange<Double>], lower: Double, upper: Double) -> [Phrase] {
        var spoken: [TimedToken] = []
        for token in words where token.end > lower && token.start < upper && !normalized(token.text).isEmpty {
            spoken.append(TimedToken(text: token.text.trimmingCharacters(in: .whitespacesAndNewlines),
                                     start: max(token.start, lower), end: min(token.end, upper)))
        }
        spoken.sort { $0.start != $1.start ? $0.start < $1.start : $0.end < $1.end }

        // 区切りにする音のない所。短い途切れは、1 つの言葉が両側へはみ出していれば数えない
        var breaks: [(start: Double, end: Double)] = []
        var next = 0
        var reach = -Double.infinity
        for range in quiet.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            let a = max(range.lowerBound, lower)
            let b = min(range.upperBound, upper)
            guard b - a >= minQuiet - slack else { continue }
            while next < spoken.count, spoken[next].start < a - 0.1 {
                reach = max(reach, spoken[next].end)
                next += 1
            }
            if b - a < sureQuiet, reach > b + 0.1 { continue }
            breaks.append((start: a, end: b))
        }

        // 音のある所
        var spans: [(start: Double, end: Double)] = []
        var cursor = lower
        for item in breaks {
            if item.start - cursor > 0.02 { spans.append((start: cursor, end: item.start)) }
            cursor = max(cursor, item.end)
        }
        if upper - cursor > 0.02 { spans.append((start: cursor, end: upper)) }
        guard !spans.isEmpty else { return [] }

        // 言葉を、いちばん長く重なる所(重ならなければ 0.4 秒以内でいちばん近い所)に入れる
        var bucket = [[TimedToken]](repeating: [], count: spans.count)
        var head = 0
        for word in spoken {
            while head < spans.count, spans[head].end < word.start - 0.4 { head += 1 }
            var best = -1
            var most = -0.4
            var k = head
            while k < spans.count, spans[k].start <= word.end + 0.4 {
                let shared = min(word.end, spans[k].end) - max(word.start, spans[k].start)
                if shared > most {
                    best = k
                    most = shared
                }
                k += 1
            }
            if best >= 0 { bucket[best].append(word) }
        }

        var result: [Phrase] = []
        for (k, span) in spans.enumerated() {
            let items = bucket[k]
            let length = span.end - span.start
            if items.isEmpty, length < 0.15 { continue }
            var covered = 0.0
            var edge = span.start
            for item in items {
                let a = max(item.start, edge)
                let b = min(item.end, span.end)
                if b > a {
                    covered += b - a
                    edge = b
                }
            }
            let texts = items.map { $0.text }
            let text = texts.contains(where: { hasJapanese($0) }) ? texts.joined() : texts.joined(separator: " ")
            result.append(Phrase(start: span.start, end: span.end, text: text, covered: covered / length,
                                 lead: normalized(texts.first ?? "")))
        }
        return result
    }

    /// 長い範囲を、limit 秒までの部分に分ける(音声認識に渡すため。元素材の秒)。
    /// 区切りは、limit の手前 4 割の中でいちばん長い、音のない所の真ん中(無ければ limit ちょうど)
    static func parts(from lower: Double, to upper: Double, limit: Double,
                      quiet: [ClosedRange<Double>]) -> [(start: Double, end: Double)] {
        guard limit > 1, upper > lower else { return [] }
        var result: [(start: Double, end: Double)] = []
        var start = lower
        while upper - start > limit {
            let earliest = start + limit * 0.6
            var cut = start + limit
            let latest = cut
            var widest = 0.0
            for range in quiet {
                let a = max(range.lowerBound, earliest)
                let b = min(range.upperBound, latest)
                if b - a > widest {
                    widest = b - a
                    cut = (a + b) / 2
                }
            }
            result.append((start: start, end: cut))
            start = cut
        }
        // 0.3 秒に満たない残りは読まない(言葉は入らない)
        if upper - start >= 0.3 { result.append((start: start, end: upper)) }
        return result
    }

    // MARK: - 決めきれない所

    /// 切ってよいか決めきれない所(長いものから limit 個までを、始まりの順に返す)。
    /// 途中に、find がもう切っている言いよどみが入っていることはある
    static func doubts(words: [TimedToken], quiet: [ClosedRange<Double>], lower: Double, upper: Double,
                       level: Int = 0, limit: Int = 3) -> [Doubt] {
        guard upper > lower, limit > 0 else { return [] }
        let list = phrases(words: words, quiet: quiet, lower: lower, upper: upper)
        guard list.count >= 2 else { return [] }
        var search = Search(phrases: list, lower: lower, upper: upper, level: level)
        search.findRestartsAfterCue()
        search.findRestarts()
        search.findFillers()
        let sure = search.gone
        let marks = list.map { phrase -> Bool in
            let text = normalized(phrase.text)
            return searching.contains { text.contains($0) }
        }
        var found: [(first: Int, last: Int, kind: Doubt.Kind)] = []
        func isTaken(_ a: Int, _ b: Int) -> Bool { found.contains { $0.first <= b && $0.last >= a } }

        // 1) 言葉を探しながら話して、同じ出だしに戻った所(30 秒まで。最後に戻った回だけを残す)
        /// i 番目からの出だし(14 文字ほど。言いよどみと、言葉を探している印は抜く)
        func opening(_ i: Int) -> String {
            var text = ""
            var k = i
            while k < list.count, text.count < 14 {
                if k > i, search.pause(before: k) > 3 || sure[k] { break }
                if search.fillers[k] != .sure { text += withoutSearching(list[k].text) }
                k += 1
            }
            return text
        }
        let openings = list.indices.map { i -> [Character] in
            guard !list[i].text.isEmpty, search.fillers[i] == .no, !sure[i], !withoutSearching(list[i].text).isEmpty else { return [] }
            return Array(opening(i))
        }
        var i = 0
        while i < list.count {
            var last: Int? = nil
            if openings[i].count >= 6 {
                for j in stride(from: i + 1, to: list.count, by: 1) {
                    let apart = list[j].start - list[i].start
                    if apart > 30 { break }
                    guard apart >= 3, commonStart(openings[i], openings[j]) >= 6 else { continue }
                    if (i..<j).contains(where: { marks[$0] }) || (i..<j).filter({ search.fillers[$0] == .sure }).count >= 2 { last = j }
                }
            }
            if let last {
                found.append((first: i, last: last - 1, kind: .again))
                i = last
            } else {
                i += 1
            }
        }
        // 2) 言葉を探しているだけの所
        var k = 0
        while k < list.count {
            guard marks[k], !sure[k] else {
                k += 1
                continue
            }
            var a = k
            var b = k
            var m = k + 1
            while m < list.count, search.pause(before: m) <= 5 {
                if marks[m] || search.fillers[m] != .no {
                    b = m
                } else if !list[m].text.isEmpty, normalized(list[m].text).count > 3 {
                    break
                }
                m += 1
            }
            while a > 0, search.fillers[a - 1] != .no, search.pause(before: a) <= 3 { a -= 1 }
            if b + 1 < list.count, !list[b + 1].text.isEmpty, list[b].end - list[a].start >= 2, !isTaken(a, b) {
                found.append((first: a, last: b, kind: .search))
            }
            k = m
        }
        // 3) 切り方が 1 つ強ければ、言い直しとみる所
        if level < 1 {
            var strong = Search(phrases: list, lower: lower, upper: upper, level: level + 1)
            strong.findRestartsAfterCue()
            strong.findRestarts()
            for cut in strong.cuts where !(cut.first...cut.last).contains(where: { sure[$0] }) && !isTaken(cut.first, cut.last) {
                found.append((first: cut.first, last: cut.last, kind: .retake))
            }
        }
        var all: [Doubt] = []
        for item in found {
            let doubt = Doubt(kind: item.kind,
                              before: item.first > 0 ? list[item.first - 1].end : lower,
                              start: list[item.first].start, end: list[item.last].end,
                              after: item.last + 1 < list.count ? list[item.last + 1].start : upper,
                              text: joined(list[item.first...item.last].map { $0.text }))
            // 1 秒も縮まない所は聞かない
            if doubt.length >= 1 { all.append(doubt) }
        }
        all.sort { $0.length != $1.length ? $0.length > $1.length : $0.start < $1.start }
        return all.prefix(limit).sorted { $0.start < $1.start }
    }

    /// 言葉を探している印と、頭の言いよどみを除いた言葉(normalized の形)
    private static func withoutSearching(_ text: String) -> String {
        var rest = withoutLeadingFillers(normalized(text))
        for word in searching { rest = rest.replacingOccurrences(of: word, with: "") }
        return rest
    }

    /// 音のある所のうち、声の区間(sound)に入っていないのに、認識した言葉がかかっている所(元素材の秒)。
    /// 「を」「は」のような短くて小さい言葉は、声の区間から漏れることがある。ここも声として扱い、切り落とさない
    static func spokenIslands(words: [TimedToken], quiet: [ClosedRange<Double>], sound: [ClosedRange<Double>],
                              lower: Double, upper: Double) -> [ClosedRange<Double>] {
        let said = words.filter { $0.end > lower && $0.start < upper && $0.end > $0.start && !normalized($0.text).isEmpty }
            .sorted { $0.start < $1.start }
        guard !said.isEmpty, !quiet.isEmpty, upper > lower else { return [] }
        // 音のない所(0.1 秒以上)と、もう声としている所を除いた残り
        let known = (quiet.filter { $0.upperBound - $0.lowerBound >= minQuiet - slack } + sound)
            .sorted { $0.lowerBound < $1.lowerBound }
        var rest: [(start: Double, end: Double)] = []
        var cursor = lower
        for range in known where range.upperBound > cursor {
            let edge = min(range.lowerBound, upper)
            if edge - cursor >= minQuiet - slack { rest.append((start: cursor, end: edge)) }
            cursor = max(cursor, range.upperBound)
        }
        if upper - cursor >= minQuiet - slack { rest.append((start: cursor, end: upper)) }
        var result: [ClosedRange<Double>] = []
        var next = 0
        for part in rest {
            while next < said.count, said[next].end <= part.start { next += 1 }
            var shared = 0.0
            var k = next
            while k < said.count, said[k].start < part.end {
                shared += max(0, min(said[k].end, part.end) - max(said[k].start, part.start))
                k += 1
            }
            if shared >= 0.5 * (part.end - part.start) { result.append(part.start...part.end) }
        }
        return result
    }

    /// 1 回分の探し物(ひと息の並びの上で、切る所に印を付けていく)
    private struct Search {
        struct Cut {
            var first: Int
            var last: Int
            var kind: Drop.Kind
        }

        let phrases: [Phrase]
        let lower: Double
        let upper: Double
        let level: Int
        let fillers: [FillerKind]
        var gone: [Bool]
        var cuts: [Cut] = []

        init(phrases: [Phrase], lower: Double, upper: Double, level: Int) {
            self.phrases = phrases
            self.lower = lower
            self.upper = upper
            self.level = level
            fillers = phrases.map { SpokenTidy.fillerKind($0.text) }
            gone = [Bool](repeating: false, count: phrases.count)
        }

        /// k 番目のひと息の、前の間(秒)
        func pause(before k: Int) -> Double {
            phrases[k].start - (k > 0 ? phrases[k - 1].end : lower)
        }

        /// j 番目から先の話(1.5 秒より長い間まで・12 秒まで・60 文字ほどまで。途中の言いよどみは抜く)
        func ahead(_ j: Int) -> String {
            var text = ""
            var k = j
            while k < phrases.count {
                if k > j, pause(before: k) > 1.5 || phrases[k].end - phrases[j].start > 12 { break }
                if k == j || fillers[k] != .sure { text = SpokenTidy.joined([text, phrases[k].text]) }
                if SpokenTidy.normalized(text).count > 60 { break }
                k += 1
            }
            return text
        }

        /// a〜b 番目の音が、だいたい文字になっているか(文字になっていない長い音は、黙って切らない)
        func isReadable(_ a: Int, _ b: Int) -> Bool {
            for phrase in phrases[a...b] {
                let length = phrase.end - phrase.start
                if phrase.text.isEmpty {
                    if length > 1.0 { return false }
                } else if phrase.covered < 0.5, length > 0.6 {
                    return false
                }
            }
            return true
        }

        /// k 番目が、「同級生？」「が…」のように、言葉を探して自分に聞いているだけの「？」か(文はまだ続いている)
        func isGuess(_ k: Int) -> Bool {
            guard SpokenTidy.asks(phrases[k].text) else { return false }
            var m = k + 1
            while m < phrases.count, m <= k + 3, !phrases[m].text.isEmpty, pause(before: m) <= SpokenTidy.maxPause {
                if SpokenTidy.isAttached(phrases[m].lead) { return true }
                guard SpokenTidy.asks(phrases[m].text), SpokenTidy.normalized(phrases[m].text).count <= 8 else { return false }
                m += 1
            }
            return false
        }

        mutating func mark(_ first: Int, _ last: Int, _ kind: Drop.Kind) {
            for k in first...last { gone[k] = true }
            cuts.append(Cut(first: first, last: last, kind: kind))
        }

        /// a 番目から b 番目の手前までに話した言葉(言いよどみは抜く)
        func said(from a: Int, before b: Int) -> String {
            SpokenTidy.joined((a..<b).filter { fillers[$0] != .sure }.map { phrases[$0].text })
        }

        /// 1) 「間違えた」「ごめんなさい」「もう一回」などのすぐあとに、同じ出だしから話し直した所
        mutating func findRestartsAfterCue() {
            for f in stride(from: 1, to: phrases.count - 1, by: 1) {
                let said = SpokenTidy.withoutLeadingFillers(SpokenTidy.normalized(phrases[f].text))
                guard !said.isEmpty, !gone[f], pause(before: f + 1) <= SpokenTidy.maxPause,
                      pause(before: f) <= SpokenTidy.maxPause else { continue }
                let clear = SpokenTidy.clearCues.first { said.contains($0) }
                guard let cue = clear ?? SpokenTidy.softCues.first(where: { said.contains($0) }),
                      said.count <= cue.count + 8 else { continue }
                let second = ahead(f + 1)
                var choice: Int? = nil
                var i = f - 1
                while i >= 0 {
                    if phrases[f].end - phrases[i].start > 20 || gone[i] || pause(before: i + 1) > SpokenTidy.maxPause { break }
                    // 言い終えた文は、はっきりした合図のあとだけ、直前の 1 つまで
                    let finished = SpokenTidy.isFinished(phrases[i].text) && !isGuess(i)
                    // おわびのあとに、言い終えた文をそっくり話し直したときは、前の文を外す
                    if finished, clear == nil, choice == nil, level >= 0, SpokenTidy.apologies.contains(cue),
                       SpokenTidy.repeatsWhole(first: phrases[i].text, second: second) {
                        choice = i
                        break
                    }
                    if finished, clear == nil || choice != nil { break }
                    if !phrases[i].text.isEmpty,
                       SpokenTidy.sameStart(first: phrases[i].text, second: second, least: clear != nil ? 3 : 4)
                        || (i < f - 1 && SpokenTidy.holdsStart(of: second, in: said(from: i, before: f))) {
                        choice = i
                    }
                    if finished { break }
                    i -= 1
                }
                if let choice, isReadable(choice, f) { mark(choice, f, .retake) }
            }
        }

        /// 2) 言いかけて間をあけ、すぐ同じ出だしから話し直した所
        mutating func findRestarts() {
            for j in stride(from: 1, to: phrases.count, by: 1) {
                guard !gone[j], !phrases[j].text.isEmpty, fillers[j] == .no else { continue }
                let second = ahead(j)
                var choice: Int? = nil
                var i = j - 1
                while i >= 0, !gone[i] {
                    let length = phrases[j - 1].end - phrases[i].start
                    if pause(before: i + 1) > SpokenTidy.maxPause || length > 8 { break }
                    let said = (i..<j).filter { !phrases[$0].text.isEmpty && fillers[$0] != .sure }
                    if !phrases[i].text.isEmpty, fillers[i] == .no, let lastSaid = said.last {
                        let first = SpokenTidy.joined(said.map { phrases[$0].text })
                        // 言いよどみをはさんでいれば、それも間とみなす
                        let gap = phrases[j].start - phrases[lastSaid].end
                        let likeness = SpokenTidy.restart(first: first, second: second, pause: gap, level: level)
                        // 長く話した前の回は、出だしがまったく同じときだけ
                        let short = length <= (level < 0 ? 2.0 : 4.0)
                        let exact = likeness == .same && level >= 0 && SpokenTidy.normalized(first).count >= 6
                        if likeness != .different, short || exact, isReadable(i, j - 1) { choice = i }
                    }
                    i -= 1
                }
                if let choice { mark(choice, j - 1, .retake) }
            }
        }

        /// ひと息がまるごと言いよどみの所(次の話が続くときだけ)
        mutating func findFillers() {
            let slack = SpokenTidy.slack
            for k in stride(from: 0, to: phrases.count - 1, by: 1) {
                guard !gone[k], fillers[k] != .no else { continue }
                let length = phrases[k].end - phrases[k].start
                guard length >= 0.15, length <= 2.5, phrases[k].covered >= 0.6 else { continue }
                let before = pause(before: k)
                let after = pause(before: k + 1)
                if k > 0, before < 0.15 - slack { continue }
                guard after >= 0.2 - slack, after <= SpokenTidy.maxPause else { continue }
                if fillers[k] == .soft, before < 0.25 - slack || after < 0.4 - slack { continue }
                if SpokenTidy.voices.contains(SpokenTidy.normalized(phrases[k].text)) {
                    let following = SpokenTidy.normalized(phrases[k + 1].text).prefix(8)
                    if following.isEmpty || SpokenTidy.reactions.contains(where: { following.contains($0) }) { continue }
                }
                mark(k, k, .filler)
            }
        }

        /// 続いた所をまとめて、元素材の秒にする
        func drops() -> [Drop] {
            var merged: [Cut] = []
            for cut in cuts.sorted(by: { $0.first < $1.first }) {
                if let last = merged.last, last.last == cut.first - 1 {
                    merged[merged.count - 1].last = cut.last
                    if cut.kind == .retake { merged[merged.count - 1].kind = .retake }
                } else {
                    merged.append(cut)
                }
            }
            var result: [Drop] = []
            for cut in merged {
                let before = cut.first > 0 ? phrases[cut.first - 1].end : lower
                // 前に切った所との間に、話が 0.5 秒も残らない言いよどみは切らない(一瞬だけのカットを作らない)
                if cut.kind == .filler, let last = result.last, before - last.after < 0.5 { continue }
                result.append(Drop(before: before, start: phrases[cut.first].start, end: phrases[cut.last].end,
                                   after: cut.last + 1 < phrases.count ? phrases[cut.last + 1].start : upper,
                                   kind: cut.kind, text: SpokenTidy.joined(phrases[cut.first...cut.last].map { $0.text })))
            }
            return result
        }
    }

    // MARK: - 言葉を比べる

    /// 比べるための形(全角と半角・大文字と小文字・のばす記号をそろえ、記号と空白を除く)
    static func normalized(_ text: String) -> String {
        let folded = text.precomposedStringWithCompatibilityMapping.lowercased()
        let bar: Unicode.Scalar = "ー"
        var kept = String.UnicodeScalarView()
        var afterBar = false
        for original in folded.unicodeScalars {
            // 「〜」「~」も、のばす記号とみる
            let scalar = original.value == 0x301C || original.value == 0x7E || original.value == 0xFF5E ? bar : original
            guard isLetterOrNumber(scalar) else { continue }
            // 続くのばす記号は 1 つにする(えーー → えー)
            if scalar == bar, afterBar { continue }
            kept.append(scalar)
            afterBar = scalar == bar
        }
        return String(kept)
    }

    private static func isLetterOrNumber(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .nonspacingMark, .spacingMark, .enclosingMark, .decimalNumber, .letterNumber, .otherNumber:
            return true
        default:
            return false
        }
    }

    static func hasJapanese(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) || (0x4E00...0x9FFF).contains($0.value) }
    }

    /// 言葉をつなぐ(日本語どうしは詰め、英語どうしは空白を入れる)
    static func joined(_ parts: [String]) -> String {
        var result = ""
        for part in parts where !part.isEmpty {
            if !result.isEmpty, !hasJapanese(result), !hasJapanese(part) { result += " " }
            result += part
        }
        return result
    }

    private static func withoutLeadingFillers(_ text: String) -> String {
        var rest = text
        var again = true
        while again {
            again = false
            if let filler = leadingFillers.first(where: { rest.hasPrefix($0) && rest.count >= $0.count + 2 }) {
                rest = String(rest.dropFirst(filler.count))
                again = true
            }
        }
        return rest
    }

    /// 「！」「？」で終わっているか(驚き・問いかけ。言いよどみ・言いかけではない)
    private static func exclaims(_ text: String) -> Bool {
        guard let last = text.trimmingCharacters(in: .whitespacesAndNewlines).last else { return false }
        return "！？!?‼⁉".contains(last)
    }

    /// 「？」で終わっているか
    private static func asks(_ text: String) -> Bool {
        guard let last = text.trimmingCharacters(in: .whitespacesAndNewlines).last else { return false }
        return "？?".contains(last)
    }

    /// ひと息の最初の言葉(normalized の形)が、前の言葉に続く助詞か(「が」「が好き」など。「がんばる」「はい」は違う)
    private static func isAttached(_ lead: String) -> Bool {
        if attached.contains(lead) { return true }
        let letters = Array(lead.prefix(2))
        guard letters.count == 2, "がをにはのでともへ".contains(letters[0]), let next = letters[1].unicodeScalars.first else { return false }
        return (0x4E00...0x9FFF).contains(next.value) || (0x30A1...0x30FA).contains(next.value)
    }

    /// 文として言い終えているか
    private static func isFinished(_ text: String) -> Bool {
        guard let last = text.trimmingCharacters(in: .whitespacesAndNewlines).last else { return false }
        return "。．.！？!?‼⁉".contains(last) || TalkCleanup.endsAsSentence(text)
    }

    private enum FillerKind {
        case no
        /// ふつうの言葉にもなる言いよどみ
        case soft
        case sure
    }

    private static func fillerKind(_ text: String) -> FillerKind {
        guard !text.isEmpty, !exclaims(text) else { return .no }
        let word = normalized(text)
        if sureFillers.contains(word) { return .sure }
        if softFillers.contains(word) { return .soft }
        // 続けて言った言いよどみ(「えーとあのー」「um, uh」)
        var rest = word
        var sure = false
        while !rest.isEmpty {
            guard let hit = allFillers.first(where: { rest.hasPrefix($0) }) else { return .no }
            if sureFillers.contains(hit) { sure = true }
            rest = String(rest.dropFirst(hit.count))
        }
        return sure ? .sure : .no
    }

    /// 長いものから
    private static let allFillers: [String] = sureFillers.union(softFillers)
        .sorted { $0.count != $1.count ? $0.count > $1.count : $0 < $1 }

    private enum Likeness: Int {
        case different = 0
        /// ほぼ同じ出だし
        case close = 1
        case same = 2
    }

    /// second が、first を言いかけたあとの話し直しか(pause: 間の長さ)
    private static func restart(first: String, second: String, pause: Double, level: Int) -> Likeness {
        let a = normalized(first)
        let b = normalized(second)
        guard !a.isEmpty, !b.isEmpty else { return .different }
        guard hasJapanese(a) else { return restartEnglish(first: first, second: second, level: level) }
        if onPurpose.contains(a) { return .different }
        let whole = compare(first, a, b, pause: pause, level: level)
        if whole == .same { return whole }
        let bare = compare(first, withoutLeadingFillers(a), withoutLeadingFillers(b), pause: pause, level: level)
        return bare.rawValue > whole.rawValue ? bare : whole
    }

    private static func compare(_ raw: String, _ first: String, _ second: String, pause: Double, level: Int) -> Likeness {
        let f = Array(first)
        let s = Array(second)
        guard f.count >= 2, !onPurpose.contains(first), Set(f).count > 1,
              !f.allSatisfy({ digits.contains($0) }) else { return .different }
        let same = second.hasPrefix(first)
        if TalkCleanup.endsAsSentence(raw) {
            // 言い終えた長い文を、まるごともう一度話した
            return level >= 0 && same && f.count >= 10 && !exclaims(raw) ? .same : .different
        }
        guard s.count >= f.count + 2 else { return .different }
        let open = isOpen(f)
        if same {
            let rest = Array(s[f.count...])
            if f.count <= 3, String(rest).hasPrefix(first) { return .different }
            if open { return pause >= (f.count >= 4 ? 0.2 : 0.35) - slack ? .same : .different }
            guard f.count >= 4, rest.count >= 3, let last = f.last, !finishedLast.contains(last),
                  pause >= 0.2 - slack, pause <= 1.2 + slack else { return .different }
            return level > 0 || particles.contains(rest[0]) ? .same : .different
        }
        guard level >= 0, open, f.count >= 5, pause >= 0.2 - slack, f[0] == s[0], f[1] == s[1] else { return .different }
        // 数字が違えば、並べて話している(「一つ目は」「二つ目は」など)
        let numbers = f.filter { digits.contains($0) }
        guard numbers == s[..<f.count].filter({ digits.contains($0) }) else { return .different }
        var near = 0.0
        for length in (f.count - 1)...(f.count + 1) {
            near = max(near, TalkCleanup.similarity(first, String(s[..<length])))
        }
        return near >= (level > 0 ? 0.7 : 0.8) ? .close : .different
    }

    /// 言いかけの形で終わっているか(助詞・「〜から」「〜けど」など)
    private static func isOpen(_ f: [Character]) -> Bool {
        let text = String(f)
        if openEndings.contains(where: { text.hasSuffix($0) }) { return true }
        guard let last = f.last else { return false }
        switch last {
        case "は", "が", "を", "に", "で", "へ", "も":
            return true
        case "と":
            return !text.hasSuffix("っと")
        case "や":
            return f.count >= 3
        case "の":
            return f.count < 2 || !"なるたいんく".contains(f[f.count - 2])
        case "て":
            return f.count >= 8
        default:
            return false
        }
    }

    private static func englishWords(_ text: String) -> [String] {
        let plain = text.lowercased().replacingOccurrences(of: "’", with: "'")
        return plain.split(whereSeparator: { !(($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == "'") }).map(String.init)
    }

    /// 先頭の words を外す(最後の 1 語は残す)
    private static func dropping(_ words: Set<String>, from list: [String]) -> [String] {
        var rest = list[...]
        while rest.count > 1, let first = rest.first, words.contains(first) { rest = rest.dropFirst() }
        return Array(rest)
    }

    private static func restartEnglish(first: String, second: String, level: Int) -> Likeness {
        let a = dropping(englishFillers, from: englishWords(first))
        let b = dropping(englishFillers, from: englishWords(second))
        guard a.count >= 2, b.count >= a.count, commonStart(a, b) == a.count, let last = a.last else { return .different }
        if a.allSatisfy({ onPurposeEnglish.contains($0) }) || Set(a).count == 1 || a.allSatisfy({ Int($0) != nil })
            || exclaims(first) { return .different }
        if first.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix(".") {
            return level >= 0 && a.count >= 5 ? .same : .different
        }
        guard b.count > a.count else { return .different }
        return englishOpen.contains(last) || a.count >= 4 ? .same : .different
    }

    /// 「間違えた」などのあとの話(second)が、first と同じ出だしで、だいたい同じ中身か。least: 同じ出だしの文字数の下限
    private static func sameStart(first: String, second: String, least: Int) -> Bool {
        let a = normalized(first)
        guard hasJapanese(a) else {
            let x = dropping(englishLinks, from: englishWords(first))
            let y = dropping(englishLinks, from: englishWords(second))
            let common = commonStart(x, y)
            return common >= 3 || (common >= 2 && 2 * common >= min(x.count, y.count))
        }
        let f = Array(withoutLeadingFillers(a))
        let s = Array(withoutLeadingFillers(normalized(second)))
        let common = commonStart(f, s)
        if common >= least, Double(common) >= 0.4 * Double(min(f.count, s.count)) { return true }
        guard common >= 2, f.count >= 8 else { return false }
        // 話し直した回の頭(8 文字以上)が、前の回の中に順番どおり入っている(途中でつかえた・少し言い換えた)
        return isWritten(s.prefix(f.count), in: f)
    }

    /// 途中でつかえながら話した前の回(いくつかのひと息)に、話し直した回(second)の頭(8 文字以上)が順番どおり入っているか
    private static func holdsStart(of second: String, in first: String) -> Bool {
        let f = Array(withoutLeadingFillers(normalized(first)))
        let s = Array(withoutLeadingFillers(normalized(second)))
        guard f.count >= 8, s.count >= 8, hasJapanese(String(f)), commonStart(f, s) >= 2 else { return false }
        return isWritten(s.prefix(min(f.count, 24)), in: f)
    }

    /// head の頭 8 文字以上のどこかまでが、f の中に順番どおり(85% 以上)入っているか
    private static func isWritten(_ head: ArraySlice<Character>, in f: [Character]) -> Bool {
        var row = [Int](repeating: 0, count: f.count + 1)
        for (i, x) in head.enumerated() {
            var current = [Int](repeating: 0, count: f.count + 1)
            for j in 1...f.count {
                current[j] = x == f[j - 1] ? row[j - 1] + 1 : max(row[j], current[j - 1])
            }
            row = current
            if i + 1 >= 8, Double(row[f.count]) >= 0.85 * Double(i + 1) { return true }
        }
        return false
    }

    /// 言い終えた文(first)を、そっくりもう一度話しているか(問いかけ・驚きは、相手に聞き直すことがあるので違う)
    private static func repeatsWhole(first: String, second: String) -> Bool {
        guard !exclaims(first) else { return false }
        let a = normalized(first)
        guard hasJapanese(a) else {
            let x = dropping(englishLinks, from: englishWords(first))
            let common = commonStart(x, dropping(englishLinks, from: englishWords(second)))
            return common >= 5 && Double(common) >= 0.8 * Double(x.count)
        }
        let f = Array(withoutLeadingFillers(a))
        let common = commonStart(f, Array(withoutLeadingFillers(normalized(second))))
        return common >= 10 && Double(common) >= 0.8 * Double(f.count)
    }

    /// 頭から同じものがいくつ続くか
    private static func commonStart<T: Equatable>(_ a: [T], _ b: [T]) -> Int {
        var count = 0
        while count < a.count, count < b.count, a[count] == b[count] { count += 1 }
        return count
    }
}
