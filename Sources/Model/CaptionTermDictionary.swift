import Foundation

// =====================================================================
// 用語の登録(字幕の自動置き換え)。
//
// 「カフェ小川」→「CAFE OGAWA」のように、音声認識が毎回同じように書き間違える固有名詞を登録しておき、
// 文字起こしのあと(AI 仕上げの前と後)に自動で置き換える。プロジェクトをまたいで使う(端末に保存)。
// 字幕を直したときの「ほかの〇か所も変えますか?」で「次からも自動で直す」を選ぶと登録される。
// 設定の「用語の登録」で追加・削除できる。
//
// 店や人の名前は、正しい書き方だけでも登録できる(from が空の CaptionTerm)。
//   - かなで聞き取られた名前を、その書き方にする(「アオゾラコーヒー」→「青空珈琲」)
//   - AI 仕上げに、変えない言葉として伝え、変えていたら使わない(CaptionFixGuard.keepsTerms)
//   - iOS 25 までの音声認識には、出てきそうな言葉として先に渡す(iOS 26 からの読み方には、渡す方法が無い)
// =====================================================================

struct CaptionTerm: Codable, Identifiable, Equatable {
    var id = UUID()
    /// 置き換える前(音声認識が書く形)。空なら、名前の正しい書き方だけを登録したもの
    var from: String
    /// 置き換えた後。空なら消す
    var to: String
}

// Read only the original characters. Protect completed expansions and stop
// ambiguous dictionary chains, including the second pass after AI polishing.
enum SafeCaptionRewrite {
    static func apply(_ input: String, rules: [(String, String)]) -> (text: String, count: Int) {
        let valid = rules.filter { !$0.0.isEmpty && $0.0 != $0.1 }
        guard valid.contains(where: { input.contains($0.0) }) else { return (input, 0) }
        let active = valid.filter { input.contains($0.0) }.sorted { $0.0.count > $1.0.count }
        let protected = Set(valid.map { $0.1 }.filter { value in
            !value.isEmpty && input.contains(value) && active.contains { value.contains($0.0) }
        })
        var rest = input[...]
        var result = ""
        var count = 0
        while let first = rest.first {
            let match = active.first { rest.hasPrefix($0.0) }
            let length = match?.0.count ?? 0
            if let original = protected.filter({ $0.count >= length && rest.hasPrefix($0) })
                .max(by: { $0.count < $1.count }) {
                result += original
                rest = rest.dropFirst(original.count)
            } else if let (old, new) = match {
                result += new
                count += 1
                rest = rest.dropFirst(old.count)
            } else {
                result.append(first)
                rest = rest.dropFirst()
            }
        }
        return (result, count)
    }
}

enum CaptionTermDictionary {
    private static let storageKey = "captions.termDictionary"

    static func load() -> [CaptionTerm] {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let terms = try? JSONDecoder().decode([CaptionTerm].self, from: data) else { return [] }
        return terms
    }

    static func save(_ terms: [CaptionTerm]) {
        if let data = try? JSONEncoder().encode(terms) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }

    /// 登録する(同じ「置き換える前」があれば、置き換えた後を新しいものにする)
    static func add(from: String, to: String) {
        let key = from.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        let value = to.trimmingCharacters(in: .whitespacesAndNewlines)
        var terms = load()
        if let i = terms.firstIndex(where: { $0.from == key }) {
            terms[i].to = value
        } else {
            terms.append(CaptionTerm(from: key, to: value))
        }
        save(terms)
    }

    /// 名前の正しい書き方を登録する(同じものがあれば何もしない)
    static func adding(name: String, to terms: [CaptionTerm]) -> [CaptionTerm] {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !terms.contains(where: { $0.from.isEmpty && $0.to == value }) else { return terms }
        return terms + [CaptionTerm(from: "", to: value)]
    }

    /// 登録した正しい書き方(名前と、置き換えたあとの言葉。同じものは 1 つに)
    static func names(in terms: [CaptionTerm]?) -> [String] {
        var seen = Set<String>()
        return (terms ?? load()).map { $0.to.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// 登録した用語で字幕の文を置き換える(長い用語から。単語ごとの時刻は文字が変わった字幕だけ付け直す)
    static func apply(to cues: [SubtitleCue], scoped: [CaptionTerm]? = nil) -> [SubtitleCue] {
        let all = scoped ?? load()
        let terms = all
            .filter { !$0.from.isEmpty && $0.from != $0.to }
            .sorted { $0.from.count > $1.from.count }
        let names = CaptionNames(all.filter { $0.from.isEmpty }.map { $0.to })
        guard !terms.isEmpty || !names.isEmpty else { return cues }
        return cues.map { cue in
            let replaced = SafeCaptionRewrite.apply(cue.text, rules: terms.map { ($0.from, $0.to) }).text
            let text = names.isEmpty ? replaced : names.spelled(replaced) { TranscriptionTokenUtilities.wordPieces($0, language: "ja") }
            guard text != cue.text else { return cue }
            return SubtitlePolisher.retexted(cue, newText: text, language: SubtitleRenderer.containsJapanese(text) ? .japanese : .english)
        }
    }
}

/// 登録した名前の正しい書き方。かなで聞き取られた名前を、その書き方にする。
/// 漢字で書かれた同じ読みの言葉(「水面が光ってる」)は、その名前のことか分からないので変えない。
/// 短い名前(「ココ」)は、ふつうの言葉(「ここ」)と見分けられないので、3 拍以上のものだけ。
/// 3 拍のひらがな(「しずか」「はるか」)もふつうの言葉のことが多いので、漢字の名前にはしない(かなの名前なら、かなの種類だけを直す)
struct CaptionNames {
    private let spellings: [(name: String, key: String)]

    init(_ names: [String]) {
        spellings = names.compactMap { name in
            let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let key = CaptionReading.key(value), CaptionReading.moraCount(key) >= 3 else { return nil }
            return (value, key)
        }
    }

    var isEmpty: Bool { spellings.isEmpty }

    /// pieces: 文を単語に分ける方法(名前は、単語の切れ目にちょうど合うときだけ直す)
    func spelled(_ text: String, pieces: (String) -> [String]) -> String {
        guard !spellings.isEmpty, text.contains(where: { CaptionReading.isKana(String($0)) }) else { return text }
        // 空白の所で分けて、空白はそのまま残す
        var result = ""
        var rest = text[...]
        while !rest.isEmpty {
            let run = rest.prefix { !$0.isWhitespace }
            if !run.isEmpty { result += spelled(run: String(run), pieces: pieces(String(run))) }
            rest = rest.dropFirst(run.count)
            let space = rest.prefix { $0.isWhitespace }
            result += space
            rest = rest.dropFirst(space.count)
        }
        return result
    }

    private func match(_ word: String) -> String? {
        guard CaptionReading.isKana(word), let key = CaptionReading.key(word),
              let name = spellings.first(where: { $0.key == key })?.name, name != word else { return nil }
        return CaptionReading.hasKatakana(word) || CaptionReading.moraCount(key) >= 4 || CaptionReading.isKana(name) ? name : nil
    }

    private func spelled(run text: String, pieces: [String]) -> String {
        guard pieces.joined() == text else { return text }
        var result = ""
        var i = 0
        while i < pieces.count {
            var found: (length: Int, text: String)? = nil
            for length in stride(from: min(6, pieces.count - i), through: 1, by: -1) {
                let run = pieces[i..<(i + length)].joined()
                var word = run
                while let last = word.last, !CaptionReading.isKana(String(last)) { word.removeLast() }
                guard !word.isEmpty, let name = match(word) else { continue }
                found = (length, name + String(run.dropFirst(word.count)))
                break
            }
            if let found {
                result += found.text
                i += found.length
            } else {
                result += pieces[i]
                i += 1
            }
        }
        return result
    }
}
