import Foundation

enum CutCaption {
    static func measured(_ words: [SubtitleWord]) -> Bool {
        guard words.count >= 2, !TranscriptEditor.hasEstimatedWordTimings(words) else { return false }
        if words.count == 2 {
            let a = words[0], b = words[1]
            let x = (a.end - a.start) / Double(max(1, a.text.count))
            let y = (b.end - b.start) / Double(max(1, b.text.count))
            if abs(a.end - b.start) < 0.001, abs(x - y) <= max(x, y) * 0.003 + 0.0001 {
                return false
            }
        }
        return true
    }

    static func apply(_ cue: SubtitleCue, mapped: SubtitleCue,
        map: (Double) -> Double) -> SubtitleCue? {
        let eps = 0.000001
        var c = mapped
        c.cutTimed = cue.cutTimed
        guard cue.duration - mapped.duration > eps else { return c }
        func review() -> SubtitleCue {
            var r = mapped
            r.cutTimed = false
            r.cutReview = true
            r.issueDismissed = false
            return r
        }
        guard cue.cutTimed, !cue.words.isEmpty else { return review() }
        var cursor = cue.start
        var lost = Set<Int>()
        var body = ""
        for (i, w) in cue.words.enumerated() {
            let token = w.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty, w.start >= cursor - eps, w.end > w.start,
            w.end <= cue.end + eps else { return review() }
            cursor = w.end
            body += token
            let left = map(w.end) - map(w.start)
            if left <= eps {
                lost.insert(i)
            } else if w.end - w.start - left > eps {
                return review()
            }
        }
        guard c.words.count + lost.count == cue.words.count,
        body.filter({ !$0.isWhitespace }) == cue.text.filter({ !$0.isWhitespace }) else {
            return review()
        }
        guard !lost.isEmpty else { return c }
        if c.words.isEmpty { return nil }
        let text = TranscriptEditor.textRemovingWords(cue.text, words: cue.words, removed: lost)
        guard !text.isEmpty,
        text.filter({ !$0.isWhitespace }) == c.words.map(\.text).joined().filter({ !$0.isWhitespace })
        else { return review() }
        c.text = text
        c.cutTimed = true
        c.translatedText = nil
        c.doubtfulWords.removeAll { !CaptionIssueCheck.containsWord($0, in: text) }
        return c
    }

    private static func bare(_ text: String) -> String { text.filter { !$0.isWhitespace } }

    private static func spelled(_ words: [SubtitleWord]) -> String { bare(words.map(\.text).joined()) }

    /// 字幕 cue の言葉のうち、from〜to(cue と同じ時刻)で半分以上聞こえるものの番号。
    /// 認識した言葉の時刻は、うしろの間まで伸びていることがあるので、長すぎる分は数えない
    private static func heard(_ cue: SubtitleCue, from: Double, to: Double) -> [Int] {
        cue.words.indices.filter { index in
            let word = cue.words[index]
            let length = min(word.end - word.start, 0.15 + 0.15 * Double(word.text.count))
            return min(to, word.start + length) - max(from, word.start) >= length * 0.5
        }
    }

    private static func placed(_ word: SubtitleWord, by map: (Double) -> Double) -> SubtitleWord {
        var moved = word
        moved.start = map(word.start)
        moved.end = map(word.end)
        return moved
    }

    /// 字幕 cue の from〜to(cue と同じ時刻)の分を、map で写した時刻に置く。言葉の時刻が分かれば、そこで聞こえる言葉だけの文にする
    /// (1 つも無ければ nil)。分からなければ、文はそのままで「要確認」の印を付ける
    static func part(of cue: SubtitleCue, from: Double, to: Double, map: (Double) -> Double) -> SubtitleCue? {
        var made = cue
        made.start = map(from)
        made.end = map(to)
        guard cue.cutTimed, !cue.words.isEmpty, spelled(cue.words) == bare(cue.text) else {
            // 端が少し欠けただけなら、そのまま
            let isWhole = from <= cue.start + 0.25 && to >= cue.end - 0.25
            made.words = isWhole ? cue.words.map { placed($0, by: map) } : []
            made.cutTimed = false
            if !isWhole {
                made.cutReview = true
                made.issueDismissed = false
            }
            return made
        }
        let kept = heard(cue, from: from, to: to)
        guard !kept.isEmpty else { return nil }
        if kept.count < cue.words.count {
            let text = TranscriptEditor.textRemovingWords(cue.text, words: cue.words, removed: Set(cue.words.indices).subtracting(kept))
            guard !text.isEmpty else { return nil }
            made.text = text
            made.translatedText = nil
            made.doubtfulWords.removeAll { !CaptionIssueCheck.containsWord($0, in: text) }
        }
        made.words = kept.map { placed(cue.words[$0], by: map) }
        made.cutTimed = true
        return made
    }

    /// 途中で切れていた字幕 old を、元の字幕 cue の続き(from〜to)の分だけのばす。
    /// 切ったときに外した言葉は、文にも戻す。手で直した文は変えない
    static func extended(_ old: SubtitleCue, with cue: SubtitleCue, from: Double, to: Double, map: (Double) -> Double) -> SubtitleCue {
        var made = old
        made.start = min(old.start, map(from))
        made.end = max(old.end, map(to))
        let isSame = bare(old.text) == bare(cue.text)
        // 手で直した文は、言葉の時刻と合わないので false
        let isShortened = !isSame && old.cutTimed
        if made.duration >= cue.duration - 0.1, isSame || (isShortened && bare(cue.text).contains(bare(old.text))) {
            // 全部そろったら、元の字幕のとおり
            if isShortened {
                made.text = cue.text
                made.translatedText = cue.translatedText
                made.doubtfulWords = cue.doubtfulWords
            }
            let shift = made.start - cue.start
            made.words = cue.words.map { placed($0) { $0 + shift } }
            made.cutReview = cue.cutReview
            made.cutTimed = cue.cutTimed
            return made
        }
        made.words = (old.words + heard(cue, from: from, to: to).map { placed(cue.words[$0], by: map) }).sorted { $0.start < $1.start }
        if isShortened {
            let text = TranscriptEditor.joined(made.words)
            made.text = text
            made.translatedText = nil
            made.doubtfulWords += cue.doubtfulWords.filter { !old.doubtfulWords.contains($0) && CaptionIssueCheck.containsWord($0, in: text) }
        }
        made.cutTimed = cue.cutTimed && !made.words.isEmpty && spelled(made.words) == bare(made.text)
        return made
    }
}
