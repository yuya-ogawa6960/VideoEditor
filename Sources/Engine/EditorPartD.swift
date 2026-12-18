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
}

enum EditBudget {
    static func allows(_ balance: Int?, question: Int, cut: Int) -> Bool {
        guard let balance, question >= 0, cut >= 0, balance >= question else { return false }
        return balance - question >= cut
    }
}
