import Foundation

// =====================================================================
// 字幕の AI 仕上げの後半: AI の返事を読み、使ってよい直しだけを字幕に入れる
// (純粋関数。通信・画面・設定に依存しないので、Linux でも検査できる。前半は SubtitlePolisher.swift)。
//
// AI は音を聞いていないので、返事をそのまま使わない:
//   - 数・打ち消し・登録した言葉・問いかけが変わった直し、別の言葉になった直しは使わない(CaptionFixGuard)
//   - 空の返事では、字幕を消さない。同じ番号が 2 回、違う文で返ってきたら、どちらも使わない
//   - 時刻は AI に作らせない。変わっていない言葉の時刻は、聞き取ったときのまま使う(CaptionWordTiming)
// =====================================================================

extension SubtitlePolisher {

    // MARK: - 応答の解析

    /// {"items":[{"i":0,"t":"..."}]} / [{"i":..}] / {"0":"..."} のいずれも受け付ける
    /// 応答テキストの終わりに付ける印(文が次の字幕に続く。apply が読んで外す)。字幕の文には出てこない制御文字
    static let continuationMarker = "\u{1F}c"

    /// readsContinuation のときは、"c":true の付いた項目のテキストの終わりに continuationMarker を付ける。
    /// 長すぎて途中で切れた返事からは、終わりまで書けている項目だけを読む
    static func parseItems(_ raw: String, readsContinuation: Bool = false) -> [Int: String]? {
        guard let object = extractJSON(raw) else {
            return texts(of: completeObjects(in: raw), readsContinuation: readsContinuation)
        }
        var array: [Any]? = object as? [Any]
        if array == nil, let dict = object as? [String: Any] {
            for key in ["items", "cues", "results", "subtitles", "data", "output"] {
                if let candidate = dict[key] as? [Any] {
                    array = candidate
                    break
                }
            }
            if array == nil {
                let anyArray = dict.values.first(where: { $0 is [Any] })
                array = anyArray as? [Any]
            }
            if array == nil {
                var map: [Int: String] = [:]
                for (key, value) in dict {
                    if let index = Int(key.trimmingCharacters(in: .whitespaces)), let text = value as? String {
                        map[index] = text
                    }
                }
                return map.isEmpty ? nil : map
            }
        }
        guard let items = array else { return nil }
        return texts(of: items, readsContinuation: readsContinuation)
    }

    /// 途中で切れた JSON の中から、閉じている { … }(中に { を含まないもの)を順に取り出す
    static func completeObjects(in raw: String) -> [Any] {
        let scalars = raw.unicodeScalars
        var objects: [Any] = []
        var start: String.UnicodeScalarView.Index? = nil
        var inString = false
        var escaped = false
        var index = scalars.startIndex
        while index < scalars.endIndex {
            let scalar = scalars[index]
            let next = scalars.index(after: index)
            if inString {
                if escaped {
                    escaped = false
                } else if scalar == "\\" {
                    escaped = true
                } else if scalar == "\"" {
                    inString = false
                }
            } else if scalar == "\"" {
                inString = true
            } else if scalar == "{" {
                start = index
            } else if scalar == "}", let from = start {
                let slice = String(String.UnicodeScalarView(scalars[from..<next]))
                if let data = slice.data(using: .utf8), let object = try? JSONSerialization.jsonObject(with: data) {
                    objects.append(object)
                }
                start = nil
            }
            index = next
        }
        return objects
    }

    /// 返事の項目(番号と文)→ 番号ごとの文(1 件も無ければ nil)。
    /// 同じ番号が違う文で 2 回出てきたら、どちらがその字幕の直しか分からない(15、15、17 のとき、2 つ目の 15 は 16 の文)ので、
    /// どちらも使わない(返事に無かった行と同じ扱い)
    private static func texts(of items: [Any], readsContinuation: Bool) -> [Int: String]? {
        var result: [Int: String] = [:]
        var unclear: Set<Int> = []
        for case let item as [String: Any] in items {
            let index = intValue(item["i"]) ?? intValue(item["index"]) ?? intValue(item["id"]) ?? intValue(item["n"])
            let text = (item["t"] as? String) ?? (item["text"] as? String) ?? (item["subtitle"] as? String)
                ?? (item["translation"] as? String)
            guard let index, let text else { continue }
            let continues = readsContinuation && ((item["c"] as? Bool) == true || (item["c"] as? String)?.lowercased() == "true")
            let answer = continues ? text + continuationMarker : text
            if let earlier = result[index], earlier != answer { unclear.insert(index) }
            result[index] = answer
        }
        for index in unclear { result[index] = nil }
        return result.isEmpty ? nil : result
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let i = value as? Int { return i }
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String, let i = Int(s.trimmingCharacters(in: .whitespaces)) { return i }
        return nil
    }

    /// 応答テキストから JSON(オブジェクトか配列)を取り出す。コードフェンスや前後の説明文があっても可。
    /// ScriptWriter など他の AI 機能からも使う
    static func extractJSON(_ raw: String) -> Any? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```") {
            if let firstNewline = text.firstIndex(of: "\n") {
                text = String(text[text.index(after: firstNewline)...])
            }
            if let fence = text.range(of: "```", options: .backwards) {
                text = String(text[..<fence.lowerBound])
            }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let data = text.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) {
            return object
        }
        let openers: [Character] = ["{", "["]
        guard let startIndex = text.firstIndex(where: { openers.contains($0) }) else { return nil }
        let closer: Character = (text[startIndex] == "{") ? "}" : "]"
        guard let endIndex = text.lastIndex(of: closer), endIndex > startIndex else { return nil }
        let slice = String(text[startIndex...endIndex])
        guard let data = slice.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    // MARK: - 適用

    /// AI の返事(番号 → 直した文)を字幕に入れる。使えない直しの字幕は、聞き取ったままにする。
    /// terms: 登録した言葉(店や人の名前)。元の文にあるのに直した文に無ければ、その直しは使わない
    static func apply(_ replies: [Int: String], to cues: [SubtitleCue], language: TranscriptionLanguage,
                      terms: [String] = []) -> [SubtitleCue] {
        var result: [SubtitleCue] = []
        result.reserveCapacity(cues.count)
        // AI が「文が次の字幕に続く」と答えた字幕の id(直しを使った字幕だけ。分けたときは最後の 1 件)
        var continuing: Set<UUID> = []
        for (index, cue) in cues.enumerated() {
            guard var reply = replies[index] else {
                result.append(cue)
                continue
            }
            var continues = reply.hasSuffix(continuationMarker)
            if continues { reply.removeLast(continuationMarker.count) }
            let original = cue.text.trimmingCharacters(in: .whitespacesAndNewlines)
            // 「？」「！」で終わる字幕は、そこで文が終わっている(「ここ入る？」「うん」を「ここ入るうん」とつながない)
            if !CaptionFixGuard.trailingMarks(original).isEmpty { continues = false }
            let stripped = stripLeadingIndex(reply.replacingOccurrences(of: "\r", with: ""), index: index, original: original)
            var pieces = stripped.components(separatedBy: "\n")
                .map { SubtitleSegmenter.cleanCueText($0) }
                .filter { !$0.isEmpty }

            // 空の返事では消さない(「うん」「ううん」のような短い返事が、AI の判断だけで消えていた)
            if pieces.isEmpty {
                result.append(cue)
                continue
            }

            var joined = pieces.joined(separator: language == .japanese ? "" : " ")
            // AI の改行で 2 つに分けるのは、元の文が 1 件の上限より長いときだけ
            if original.count <= SubtitleSegmenter.characterLimit(language) { pieces = [joined] }
            // 「ここ入る？」を「ここ入る。」にしていたら、終わりの印を戻す
            if !continues {
                joined = CaptionFixGuard.restoringEnding(original: original, candidate: joined)
                if pieces.count == 1 { pieces = [joined] }
            }
            // 前後の字幕の本文(AI が字幕をまとめて番号がずれると、隣の字幕の文がこの字幕に入ってくる)
            let previous = index > 0 ? cues[index - 1].text : ""
            let next = index + 1 < cues.count ? cues[index + 1].text : ""
            guard isPlausible(original: original, candidate: joined, previous: previous, next: next, terms: terms) else {
                result.append(cue)
                continue
            }

            if pieces.count == 1 || cue.duration < 1.6 {
                result.append(retexted(cue, newText: pieces.count == 1 ? pieces[0] : joined, language: language))
            } else {
                result.append(contentsOf: split(cue, into: Array(pieces.prefix(3)), language: language))
            }
            if continues, let last = result.last { continuing.insert(last.id) }
        }
        // AI が「次に続く」と答えなくても、助詞で終わる字幕は文の途中と見なす(AI は「東京は。」と句点を付けるだけで、
        // 続くとは答えないことがあった。1.12.113)
        if language == .japanese {
            for cue in result where endsMidSentence(cue.text) {
                continuing.insert(cue.id)
            }
        }
        return joinContinued(result, continuing: continuing, language: language)
    }

    /// 文がここで終わらない助詞(この字で終わる字幕は、次の字幕に文が続く)
    private static let midSentenceParticles: Set<Character> = ["は", "が", "を", "に", "へ", "も", "や", "と"]
    /// 助詞の字で終わるが、文の終わりにもなる言い方(あいさつ・言いさし)。ここで終わる字幕はそのままにする
    private static let sentenceFinalEndings: [String] = [
        "こんにちは", "こんばんは", "では", "または",
        "かも", "とも", "のに", "ように", "ために", "くせに", "わりに", "ことに",
        "ですが", "ますが", "だが", "たが", "んだが", "けれども", "けども",
        "だと", "かと", "すると", "なんと", "ちゃんと", "きっと", "もっと", "ずっと", "やっと", "ちょっと", "ほっと",
        "とは", "には", "かは",
    ]

    /// 日本語の字幕が文の途中で終わっているか(終わりの句読点を除いて、助詞で終わる)。
    /// 「の」は「〜なの。」「行くの?」のように文の終わりにもなるので、前がひらがなでないとき(「iPhoneの」「私の」)だけ。
    /// ? ! で終わる字幕は、そこで文が終わっている
    static func endsMidSentence(_ text: String) -> Bool {
        var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let last = body.last, "？?！!…".contains(last) { return false }
        while let last = body.last, "。.．、,，".contains(last) || last.isWhitespace {
            body.removeLast()
        }
        guard body.count >= 2, let last = body.last else { return false }
        if sentenceFinalEndings.contains(where: { body.hasSuffix($0) }) { return false }
        if midSentenceParticles.contains(last) { return true }
        if last == "の" {
            let before = body[body.index(before: body.index(before: body.endIndex))]
            let isHiragana = before.unicodeScalars.allSatisfy { (0x3040...0x309F).contains($0.value) }
            return !isHiragana
        }
        return false
    }

    // MARK: - 文の途中で分かれた字幕

    /// つなぐのは、間がこれ以下のときだけ(秒)。これより長い間をまたぐと、字幕が話すよりずっと前から出てしまう
    static let continuedJoinMaxGap: Double = 2.0
    /// つないだ字幕の長さの上限(秒。SubtitleSegmenter の 1 件の上限と同じ)
    static let continuedJoinMaxDuration: Double = 6.0

    /// つないだ字幕の文字数の上限(SubtitleSegmenter の 1 件の上限と同じ)
    static func continuedJoinMaxLength(_ language: TranscriptionLanguage) -> Int {
        SubtitleSegmenter.characterLimit(language)
    }

    /// 話す間があいて 1 つの文が複数の字幕に分かれたもの(continuing = AI が「次に続く」と答えた字幕)を整える。
    /// 間が短く、つないでも 1 件の上限に収まるなら次の字幕とつなぐ。そうでなければ字幕は分けたまま、終わりの句点だけ外す
    /// (「東京は。」「お昼から。」「雨です。」のように、文の途中に「。」が付いていた)。
    /// つなぐかどうかの判断だけを AI に任せ、文と時刻はここで作る(AI に字幕をまとめさせると番号がずれるため)
    static func joinContinued(_ cues: [SubtitleCue], continuing: Set<UUID>, language: TranscriptionLanguage) -> [SubtitleCue] {
        guard !continuing.isEmpty else { return cues }
        var result: [SubtitleCue] = []
        result.reserveCapacity(cues.count)
        // result の最後の字幕が「次に続く」か
        var lastContinues = false
        for cue in cues {
            if lastContinues, let previous = result.last {
                let head = droppingSentencePeriod(previous.text)
                let separator = language == .japanese ? "" : " "
                let joinedText = head + separator + cue.text
                let gap = cue.start - previous.end
                if gap <= continuedJoinMaxGap, cue.start >= previous.start,
                   max(previous.end, cue.end) - previous.start <= continuedJoinMaxDuration,
                   joinedText.count <= continuedJoinMaxLength(language) {
                    result[result.count - 1] = joined(previous, cue, text: joinedText, language: language)
                    lastContinues = continuing.contains(cue.id)
                    continue
                }
                result[result.count - 1] = retexted(previous, newText: head, language: language)
            }
            result.append(cue)
            lastContinues = continuing.contains(cue.id)
        }
        // 最後の字幕が「次に続く」のまま(次が無い)なら、句点はそのまま
        return result
    }

    /// 終わりの句点(。と .)を外す。? ! … は意味があるので残す
    static func droppingSentencePeriod(_ text: String) -> String {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = trimmed.last, last == "。" || last == "." || last == "．" || last == "、" {
            trimmed.removeLast()
        }
        return trimmed.isEmpty ? text : trimmed
    }

    /// 2 つの字幕を 1 件にする(id と始まりは前の字幕、終わりは後ろの字幕)
    private static func joined(_ a: SubtitleCue, _ b: SubtitleCue, text: String, language: TranscriptionLanguage) -> SubtitleCue {
        var merged = a
        merged.end = max(a.end, b.end)
        merged.text = text
        let (words, isMeasured) = retimed(a.words + b.words, newText: text, start: merged.start, end: merged.end, language: language)
        merged.words = words
        merged.cutTimed = a.cutTimed && b.cutTimed && isMeasured
        merged.doubtfulWords = a.doubtfulWords + b.doubtfulWords
        merged.issueDismissed = a.issueDismissed && b.issueDismissed
        let fillers = (a.removedFillers?.words ?? []) + (b.removedFillers?.words ?? [])
        merged.removedFillers = fillers.isEmpty ? nil
            : RemovedSubtitleFillers(words: fillers, cueStart: merged.start, cueEnd: merged.end)
        return merged
    }

    /// 「12: 本文」のように番号が混入していたら外す。
    /// 12 番の字幕が「12:30に集合」のとき、頭の「12:」は番号ではない(「30に集合」になっていた)
    static func stripLeadingIndex(_ text: String, index: Int, original: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["\(index): ", "\(index):", "\(index). ", "\(index)） ", "\(index)) "] where trimmed.hasPrefix(prefix) {
            if original.hasPrefix("\(index)") { return trimmed }
            let rest = trimmed.dropFirst(prefix.count)
            if prefix.hasSuffix(":"), let first = rest.first, first.isNumber { return trimmed }
            return String(rest).trimmingCharacters(in: .whitespaces)
        }
        return trimmed
    }

    /// AI の直した文を、この字幕に使ってよいか。
    /// AI(特に端末内の小さいモデル)が字幕をまとめて番号を振り直すと、後ろの字幕の文が 1 つずつ前の字幕に入り、
    /// 字幕が声よりどんどん先に出るようになる(1.12.46 まで)。次のどれかなら使わず、元の文(時刻どおり)のままにする:
    /// - 元の文より大きく長い(内容の追加や、隣の字幕を取り込んだ)/ 大きく短い
    /// - 元の文と似ていない(文字の 2 つ組の重なりで比べる)
    /// - 元の文より、前後の字幕の文のほうに似ている(番号がずれている)
    /// - 元の文に無かった前後の字幕の文が、まるごと入っている(「お昼から」が「お昼から。雨です。」になり、
    ///   次の字幕「雨です。」と同じ言葉が 2 回出ていた。短い字幕では長さと似ている度合いの確認を通ってしまう。1.12.112 まで)
    /// - 数・打ち消し・登録した言葉が変わった(「1800円」→「180円」、「行かない」→「行く」。文字はほとんど同じなので、
    ///   似ている度合いでは見つからない。CaptionFixGuard)
    static func isPlausible(original: String, candidate: String, previous: String = "", next: String = "",
                            terms: [String] = []) -> Bool {
        let own = normalizedForComparison(original)
        let fixed = normalizedForComparison(candidate)
        guard !fixed.isEmpty, candidate.count <= 240 else { return false }
        // 記号のほかは同じ文。記号が数の一部のときは、値が変わっていないかを見る(「3.5キロ」→「35キロ」)
        if own == fixed { return CaptionFixGuard.keepsNumbers(original: original, candidate: candidate) }
        guard CaptionFixGuard.keepsMeaning(original: original, candidate: candidate, terms: terms) else { return false }
        // 短い文は似ている度合いでは見分けられない(「うん」→「はい」)
        if own.count < 4, !CaptionFixGuard.isSameShortText(own, fixed, sameReading: {
            CaptionReading.isSame(original, candidate)
        }) { return false }
        return isSimilar(original: original, candidate: candidate, previous: previous, next: next)
    }

    /// 文の長さと文字の重なりが、元の文の直しといえる範囲か(前後の字幕の文を取り込んでいないか)
    private static func isSimilar(original: String, candidate: String, previous: String, next: String) -> Bool {
        let a = normalizedForComparison(original).count
        let b = normalizedForComparison(candidate).count
        // 校正は句読点を足し、フィラーを削るだけなので、元より大きく長くはならない
        if b > max(Int((Double(a) * 1.5).rounded(.up)) + 2, a + 4) { return false }
        if a >= 6, Double(b) < Double(a) * 0.35 { return false }
        let own = similarity(original, candidate)
        if a >= 4, own < 0.35 { return false }
        for neighbor in [previous, next] where normalizedForComparison(neighbor).count >= 2 {
            if similarity(neighbor, candidate) > own + 0.05 { return false }
        }
        if absorbsNeighbor(original: original, candidate: candidate, previous: previous, next: next) { return false }
        return true
    }

    /// 直した文が、隣の字幕の文をまるごと取り込んでいるか(元の文には無かったもの)。
    /// 次の字幕の文は終わりに、前の字幕の文は頭に付く。2 文字以下の隣の文は、たまたま含まれることがあるので見ない
    static func absorbsNeighbor(original: String, candidate: String, previous: String, next: String) -> Bool {
        let own = String(normalizedForComparison(original))
        let fixed = String(normalizedForComparison(candidate))
        let after = String(normalizedForComparison(next))
        if after.count >= 3, fixed.count > after.count, fixed.hasSuffix(after), !own.contains(after) { return true }
        let before = String(normalizedForComparison(previous))
        if before.count >= 3, fixed.count > before.count, fixed.hasPrefix(before), !own.contains(before) { return true }
        return false
    }

    /// 比べるための形(小文字にして、空白・句読点・記号を除く)
    static func normalizedForComparison(_ text: String) -> [Character] {
        Array(text.lowercased().filter { !$0.isWhitespace && !$0.isPunctuation && !$0.isSymbol })
    }

    /// 2 つの文の似ている度合い(0...1)。文字の 2 つ組(バイグラム)の Dice 係数。1 文字しかないときは文字の重なり
    static func similarity(_ lhs: String, _ rhs: String) -> Double {
        let x = normalizedForComparison(lhs)
        let y = normalizedForComparison(rhs)
        guard !x.isEmpty, !y.isEmpty else { return 0 }
        if x.count < 2 || y.count < 2 {
            let common = Set(x).intersection(Set(y)).count
            return Double(common) / Double(max(Set(x).count, Set(y).count))
        }
        func bigrams(_ chars: [Character]) -> [String: Int] {
            var counts: [String: Int] = [:]
            for i in 0..<(chars.count - 1) {
                counts[String(chars[i]) + String(chars[i + 1]), default: 0] += 1
            }
            return counts
        }
        let bx = bigrams(x)
        let by = bigrams(y)
        var common = 0
        for (gram, count) in bx {
            common += min(count, by[gram] ?? 0)
        }
        return 2 * Double(common) / Double((x.count - 1) + (y.count - 1))
    }

    /// 本文を直した字幕。聞き取った単語の時刻は、変わっていない言葉にそのまま使う。
    /// 時刻をそのまま使えたら、動画を切ったときに、切った言葉だけを外せる(cutTimed)
    static func retexted(_ cue: SubtitleCue, newText: String, language: TranscriptionLanguage) -> SubtitleCue {
        guard cue.text != newText else { return cue }
        var updated = cue
        let (words, isMeasured) = retimed(cue.words, newText: newText, start: cue.start, end: cue.end, language: language)
        updated.words = words
        updated.text = newText
        updated.cutTimed = cue.cutTimed && isMeasured
        return updated
    }

    /// 1 つの cue を pieces に分割(聞き取った単語の時刻があれば、その言葉を言い始めた時刻で分ける。無ければ文字数比)
    private static func split(_ cue: SubtitleCue, into pieces: [String], language: TranscriptionLanguage) -> [SubtitleCue] {
        let weights = pieces.map { Double(max(1, $0.count)) }
        let total = max(1, weights.reduce(0, +))
        let span = max(0, cue.end - cue.start)
        let spoken = CutCaption.measured(cue.words)
            ? CaptionWordTiming.align(cue.words, to: pieces, start: cue.start, end: cue.end)?.words : nil
        var cursor = cue.start
        var result: [SubtitleCue] = []
        for (i, piece) in pieces.enumerated() {
            let evenEnd = min(cue.end, cursor + span * weights[i] / total)
            let pieceEnd = (i == pieces.count - 1) ? cue.end : max(cursor + 0.2, spoken.map { $0[i + 1].start } ?? evenEnd)
            var newCue = SubtitleCue(id: i == 0 ? cue.id : UUID(), start: cursor, end: pieceEnd, text: piece)
            newCue.copyAppearance(from: cue)
            if !cue.words.isEmpty {
                let inRange = cue.words.filter { word in
                    let mid = (word.start + word.end) / 2
                    return mid >= cursor && mid < pieceEnd + 0.000_001
                }
                if inRange.isEmpty {
                    newCue.words = TranscriptionTokenUtilities.distributeEvenly(
                        text: piece, start: cursor, end: pieceEnd, language: language.languageCode)
                        .map { SubtitleWord(text: $0.text, start: $0.start, end: $0.end) }
                } else {
                    let (words, isMeasured) = retimed(inRange, newText: piece, start: cursor, end: pieceEnd, language: language)
                    newCue.words = words
                    newCue.cutTimed = cue.cutTimed && isMeasured
                }
            }
            // 取り除いた言いよどみ(言いよどみカットの候補)は、それ以降で終わる最初の字幕に持たせる(SubtitleSegmenter と同じ)
            if let removed = cue.removedFillers {
                let isLast = i == pieces.count - 1
                let fillers = removed.words.filter { word in
                    (isLast || word.end <= pieceEnd) && (i == 0 || word.end > cursor)
                }
                if !fillers.isEmpty {
                    newCue.removedFillers = RemovedSubtitleFillers(words: fillers, cueStart: cursor, cueEnd: pieceEnd)
                }
            }
            result.append(newCue)
            cursor = pieceEnd
        }
        return result
    }

    /// 本文を一度に直した cue の単語タイミング。聞き取った時刻のある単語なら、変わっていない文字の時刻をそのまま使う(isMeasured)。
    /// 文字数で割り振った時刻しか無いときや、文がほとんど変わったときは rescaleWords と同じ
    static func retimed(_ words: [SubtitleWord], newText: String, start: Double, end: Double,
                        language: TranscriptionLanguage) -> (words: [SubtitleWord], isMeasured: Bool) {
        if CutCaption.measured(words) {
            let pieces = TranscriptionTokenUtilities.wordPieces(newText, language: language.languageCode)
            if let aligned = CaptionWordTiming.align(words, to: pieces, start: start, end: end) {
                return (aligned.words, aligned.kept >= 0.7 && CutCaption.measured(aligned.words))
            }
        }
        return (rescaleWords(words, newText: newText, start: start, end: end, language: language), false)
    }

    /// 本文が変わった cue の単語タイミングを新しい本文に合わせる。
    /// 単語数が同じならテキストだけ差し替え、違えば元の単語列の時間範囲に文字数比で配分する。
    /// (手で 1 文字ずつ直す画面はこちらを使う。途中の形に合わせて区間が縮んでいかないように、いつも元の区間全体に配る)
    static func rescaleWords(_ words: [SubtitleWord], newText: String, start: Double, end: Double,
                             language: TranscriptionLanguage) -> [SubtitleWord] {
        guard !words.isEmpty else { return [] }
        let pieces = TranscriptionTokenUtilities.wordPieces(newText, language: language.languageCode)
        guard !pieces.isEmpty else { return [] }
        if pieces.count == words.count {
            var result: [SubtitleWord] = []
            for (word, piece) in zip(words, pieces) {
                result.append(SubtitleWord(text: piece, start: word.start, end: word.end))
            }
            return result
        }
        var rangeStart = max(start, words[0].start)
        var rangeEnd = min(end, words[words.count - 1].end)
        if rangeEnd <= rangeStart + 0.05 {
            rangeStart = start
            rangeEnd = max(end, start + 0.2)
        }
        return TranscriptionTokenUtilities.distributeEvenly(text: newText, start: rangeStart, end: rangeEnd,
                                                            language: language.languageCode)
            .map { SubtitleWord(text: $0.text, start: $0.start, end: $0.end) }
    }
}
