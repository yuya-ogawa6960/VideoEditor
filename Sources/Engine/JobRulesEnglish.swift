import Foundation

/// 英語で書かれた依頼文の読み取り。JobRules.parse が日本語として読めなかった行に使う。
/// 日本語と同じく、行の全体が決まった形に合ったときだけ読み取る(一部だけ合った行は「要確認」のまま残す)。
/// 例: "Under 60 seconds" / "Mention "Brand" at least 2 times" / "Do not say "cheap"" /
///     "At 12s change "old" to "new"" / "Set the music to 20%" / "Check 0:20"
enum JobRulesEnglish {
    /// 秒・分の長さ(名前つきの組 n と unit)
    private static func length(_ tag: String) -> String {
        "(?<n\(tag)>[0-9]{1,4})\\s*(?<unit\(tag)>seconds?|secs?|s|minutes?|mins?|m)"
    }
    /// 作品の中の時刻(12s / 12 seconds / 0:12)
    private static func time(_ tag: String) -> String {
        "(?:(?<t\(tag)>[0-9]{1,4})\\s*(?:seconds?|secs?|s)|(?<tm\(tag)>[0-9]{1,2}):(?<ts\(tag)>[0-5][0-9]))"
    }
    /// かっこでくくった言葉(" " / “ ” / 「 」)
    private static func word(_ tag: String, _ limit: Int) -> String {
        "[\"“「](?<\(tag)>[^\"“”「」]{1,\(limit)})[\"”」]"
    }
    private static let please = "(?:please\\s+)?"
    private static let lengthHead = "(?:(?:the\\s+)?(?:video\\s+)?(?:length|duration|runtime)\\s*(?:[:：-]|is|should\\s+be|must\\s+be)?\\s*)?"
    private static let music = "(?:the\\s+)?(?:bgm|music|background\\s+music)"
    private static let label = "(?:an?\\s+|the\\s+)?(?:pr|#?ad|sponsored|paid\\s+partnership)(?:\\s+(?:label|tag|disclosure|notice|mark))?"
    private static let count = "(?:\\s*,?\\s*(?:at\\s+least\\s+)?(?:(?<count>[1-9][0-9]?)\\s*(?:times?|x)|(?<once>once))(?:\\s+or\\s+more)?)?"

    /// 行の全体が pattern に合えば、名前つきの組を返す(合わなかった組は入らない)
    static func match(_ pattern: String, _ line: String, names: [String]) -> [String: String]? {
        guard let regex = try? NSRegularExpression(pattern: "^(?:" + pattern + ")$", options: [.caseInsensitive]),
              let found = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line))
        else { return nil }
        var result = [String: String]()
        for name in names {
            let range = found.range(withName: name)
            if range.location != NSNotFound, let swiftRange = Range(range, in: line) {
                result[name] = String(line[swiftRange])
            }
        }
        return result
    }

    /// 行頭の記号・番号と行末の句読点を外す
    static func cleaned(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "^(?:[-*•‣·・]|\\(?[0-9]{1,2}[.)])\\s+", with: "", options: .regularExpression)
            .replacingOccurrences(of: "[.!。]+$", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func seconds(_ found: [String: String], _ tag: String = "") -> Int? {
        guard let text = found["n" + tag], let value = Int(text), value > 0 else { return nil }
        let isMinutes = (found["unit" + tag] ?? "").lowercased().hasPrefix("m")
        let total = isMinutes ? value * 60 : value
        return total <= 9999 ? total : nil
    }

    private static func moment(_ found: [String: String], _ tag: String) -> Double? {
        if let text = found["t" + tag], let value = Double(text) { return value }
        if let minutes = found["tm" + tag].flatMap { Double($0) }, let secs = found["ts" + tag].flatMap { Double($0) } {
            return minutes * 60 + secs
        }
        return nil
    }

    /// 読み取れなければ nil
    static func parse(_ raw: String, revision: Bool) -> JobRule? {
        let s = cleaned(raw)
        guard !s.isEmpty, s.count <= 300 else { return nil }
        return revision ? revisionRule(s) : briefRule(s)
    }

    /// 「1 回以上」とはっきり書いてあるか(前に決めた回数を外すときに使う)
    static func saysOnce(_ raw: String) -> Bool {
        raw.range(of: "\\bat\\s+least\\s+(?:1\\s*(?:times?|x)|once|one\\s+time)\\b",
                  options: [.regularExpression, .caseInsensitive]) != nil
    }

    // MARK: - 条件(依頼文)

    private static func briefRule(_ s: String) -> JobRule? {
        let lengthNames = ["n", "unit"]
        let maximums = [
            lengthHead + "(?:max(?:imum)?(?:\\s+of)?|up\\s+to|no\\s+(?:longer|more)\\s+than|not\\s+over|under|within|at\\s+most|less\\s+than)\\s*[:：]?\\s*" + length(""),
            lengthHead + length("") + "\\s*(?:or\\s+(?:less|shorter|under)|max(?:imum)?|at\\s+most|tops)",
            please + "keep\\s+(?:it|the\\s+video)\\s+(?:under|within|to)\\s+" + length("") + "(?:\\s+or\\s+less)?"
        ]
        for pattern in maximums {
            if let found = match(pattern, s, names: lengthNames), let n = seconds(found) { return .maximum(n) }
        }
        let minimums = [
            lengthHead + "(?:min(?:imum)?(?:\\s+of)?|at\\s+least|no\\s+(?:shorter|less)\\s+than|over|more\\s+than)\\s*[:：]?\\s*" + length(""),
            lengthHead + length("") + "\\s*(?:or\\s+(?:more|longer|over)|min(?:imum)?|at\\s+least|\\+)"
        ]
        for pattern in minimums {
            if let found = match(pattern, s, names: lengthNames), let n = seconds(found) { return .minimum(n) }
        }

        // 禁止を先に見る("must not be used" を必須と読まないように)
        let forbidden = [
            please + "(?:do\\s+not|don[’']t|never|avoid|no)\\s+(?:(?:say(?:ing)?|mention(?:ing)?|us(?:e|ing)|includ(?:e|ing))\\s+)?(?:the\\s+(?:word|phrase)\\s+)?" + word("w", 40),
            word("w", 40) + "\\s+(?:is\\s+)?(?:forbidden|prohibited|banned|not\\s+allowed|ng)",
            word("w", 40) + "\\s+(?:must|should|can)\\s*(?:not|n[’']t)\\s+be\\s+(?:said|mentioned|included|used)",
            "(?:forbidden|prohibited|banned|ng)(?:\\s+(?:word|phrase))?\\s*[:：]\\s*" + word("w", 40)
        ]
        for pattern in forbidden {
            if let found = match(pattern, s, names: ["w"]), let w = found["w"] { return .forbidden(w) }
        }

        let required = [
            please + "(?:(?:you\\s+)?must\\s+(?:say|mention|include|use)|(?:be\\s+sure\\s+to\\s+|always\\s+)?(?:say|mention|include))\\s+(?:the\\s+(?:word|phrase)\\s+)?" + word("w", 40) + count,
            word("w", 40) + "\\s+(?:is\\s+required|is\\s+a\\s+must|must\\s+be\\s+(?:said|mentioned|included|used))" + count,
            "(?:required|must\\s+say|product\\s+name|brand\\s+name)(?:\\s+(?:word|phrase))?\\s*[:：]\\s*" + word("w", 40) + count
        ]
        for pattern in required {
            if let found = match(pattern, s, names: ["w", "count", "once"]), let w = found["w"] {
                return .required(w, found["count"].flatMap { Int($0) } ?? 1)
            }
        }

        if let n = opening(s) { return .opening(n ?? 3) }
        return nil
    }

    /// 冒頭の PR 表記。合わなければ nil、秒数が書かれていなければ .some(nil)
    private static func opening(_ s: String) -> Int?? {
        let secondsPart = "(?:\\s+for\\s+(?<n>[1-9][0-9]?)\\s*(?<unit>seconds?|secs?|s))?"
        let patterns = [
            please + "(?:(?:show|add|put|include|display)\\s+)?" + label + "\\s+(?:at|in|on)\\s+the\\s+(?:very\\s+)?(?:start|beginning|opening|top)" + secondsPart,
            please + "(?:start|open|begin)\\s+with\\s+" + label + secondsPart
        ]
        for pattern in patterns {
            if let found = match(pattern, s, names: ["n", "unit"]) {
                return .some(found["n"].flatMap { Int($0) })
            }
        }
        return nil
    }

    // MARK: - 修正の依頼

    private static func revisionRule(_ s: String) -> JobRule? {
        let timeNames = ["ta", "tma", "tsa", "tb", "tmb", "tsb"]
        let replaces = [
            "(?:(?:at|around|@)\\s*" + time("a") + "\\s*[,:：]?\\s*)?" + please
                + "(?:change|replace|fix|correct|rename|update)\\s+(?:all\\s+)?" + word("old", 80)
                + "\\s*(?:to|with|into|->|→|=>)\\s*" + word("new", 80)
                + "(?:\\s+(?:at|around|@)\\s*" + time("b") + ")?(?:\\s+(?:everywhere|throughout|in\\s+all\\s+(?:places|captions)))?"
        ]
        for pattern in replaces {
            if let found = match(pattern, s, names: ["old", "new"] + timeNames),
               let old = found["old"], let new = found["new"], old != new {
                return .replace(old, new, moment(found, "a") ?? moment(found, "b"))
            }
        }

        let volumes = [
            please + "(?:(?:set|change|lower|raise|turn|reduce|bring)\\s+)?" + music + "(?:\\s+volume)?\\s+(?:(?:down|up)\\s+)?(?:to|at)\\s+(?<v>[0-9]{1,3})\\s*[%％]",
            music + "(?:\\s+volume)?\\s*[:：]\\s*(?<v>[0-9]{1,3})\\s*[%％]"
        ]
        for pattern in volumes {
            if let found = match(pattern, s, names: ["v"]), let v = found["v"].flatMap { Int($0) }, v <= 100 {
                return .volume(Float(v) / 100)
            }
        }
        if match(please + "(?:no|remove|delete|cut|drop)\\s+" + music, s, names: []) != nil { return .noMusic }

        if let n = opening(s), let seconds = n { return .label(seconds) }

        let visit = "(?:" + please + "(?:check|recheck|review|look\\s+at|see)\\s+(?:at\\s+|around\\s+)?|at\\s+|around\\s+|near\\s+|@\\s*)"
            + time("a") + "(?:[^0-9A-Za-z:].*)?"
        if let found = match(visit, s, names: timeNames), let t = moment(found, "a") { return .visit(t) }
        return nil
    }
}
