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

    /// 字幕の出ていた絵のうち、いま映っている所 1 つ分。from〜to は元の作品の秒、start〜end はいまの動画の秒
    struct Shown: Equatable {
        var from: Double
        var to: Double
        var start: Double
        var end: Double

        func place(_ time: Double) -> Double {
            let length = to - from
            guard length > 0.0005 else { return start }
            let scale = abs(end - start - length) < 0.000001 ? 1 : (end - start) / length
            return start + (min(max(time, from), to) - from) * scale
        }

        /// いまの動画の lower〜upper に入る分だけ
        func within(_ lower: Double, _ upper: Double) -> Shown? {
            guard min(end, upper) - max(start, lower) > 0.01 else { return nil }
            var part = self
            let scale = (to - from) / (end - start)
            if lower > start {
                part.start = lower
                part.from = from + (lower - start) * scale
            }
            if upper < end {
                part.end = upper
                part.to = to - (end - upper) * scale
            }
            return part
        }
    }

    /// 切ってある所の時刻は、次に映る所の頭
    private static func place(_ time: Double, in parts: [Shown]) -> Double {
        (parts.first { time <= $0.to } ?? parts[parts.count - 1]).place(time)
    }

    private static func placed(_ word: SubtitleWord, in parts: [Shown]) -> SubtitleWord {
        var moved = word
        moved.start = place(word.start, in: parts)
        moved.end = place(word.end, in: parts)
        return moved
    }

    /// 字幕 cue の言葉のうち、parts で半分以上聞こえるものの番号。
    /// 認識した言葉の時刻は、うしろの間まで伸びていることがあるので、長すぎる分は数えない
    private static func heard(_ cue: SubtitleCue, in parts: [Shown]) -> [Int] {
        cue.words.indices.filter { index in
            let word = cue.words[index]
            let length = max(0.02, min(word.end - word.start, 0.15 + 0.15 * Double(word.text.count)))
            let shown = parts.reduce(0.0) { sum, part in
                sum + max(0, min(part.to, word.start + length) - max(part.from, word.start))
            }
            return shown >= length * 0.5
        }
    }

    /// 言葉の時刻が分かっていて、文とも合っているか
    private static func isTimed(_ cue: SubtitleCue) -> Bool {
        cue.cutTimed && !cue.words.isEmpty && spelled(cue.words) == bare(cue.text)
    }

    /// 字幕 cue が、parts に全部入っているか(端が少し欠けただけなら true)
    private static func isWhole(_ cue: SubtitleCue, in parts: [Shown]) -> Bool {
        cue.duration - parts.reduce(0.0) { $0 + $1.to - $1.from } <= min(0.4, cue.duration * 0.2)
    }

    /// 文を、cue の言葉のうち kept だけにする(全部なら、元の字幕のとおり)。言葉の時刻は、あとで入れる
    private static func tell(_ kept: Set<Int>, of cue: SubtitleCue, in made: inout SubtitleCue) {
        guard kept.count < cue.words.count else {
            made.text = cue.text
            made.translatedText = cue.translatedText
            made.doubtfulWords = cue.doubtfulWords
            return
        }
        let text = TranscriptEditor.textRemovingWords(cue.text, words: cue.words, removed: Set(cue.words.indices).subtracting(kept))
        made.text = text
        made.translatedText = nil
        made.doubtfulWords = cue.doubtfulWords.filter { CaptionIssueCheck.containsWord($0, in: text) }
    }

    /// 字幕 cue の、いま映っている所 parts の分。言葉の時刻が分かれば、そこで聞こえる言葉だけの文にする
    /// (1 つも無ければ nil)。分からなければ、文はそのままで「要確認」の印を付ける
    static func part(of cue: SubtitleCue, in parts: [Shown]) -> SubtitleCue? {
        guard let first = parts.first, let last = parts.last else { return nil }
        var made = cue
        made.start = first.start
        made.end = last.end
        guard isTimed(cue) else {
            let whole = isWhole(cue, in: parts)
            made.words = whole ? cue.words.map { placed($0, in: parts) } : []
            made.cutTimed = false
            if !whole {
                made.cutReview = true
                made.issueDismissed = false
            }
            return made
        }
        let kept = heard(cue, in: parts)
        guard !kept.isEmpty else { return nil }
        tell(Set(kept), of: cue, in: &made)
        guard !made.text.isEmpty else { return nil }
        made.words = kept.map { placed(cue.words[$0], in: parts) }
        made.cutTimed = true
        return made
    }

    /// 途中で切れていた字幕 old を、いま映っている所 parts までのばす。added: そのうち、いま戻した分。
    /// 切ったときに外した言葉は、文にも戻す(そろえば、元の字幕 cue のとおり)。手で直した文は変えない
    static func completed(_ old: SubtitleCue, with cue: SubtitleCue, parts: [Shown], added: Shown) -> SubtitleCue {
        guard let first = parts.first, let last = parts.last else { return old }
        var made = old
        made.start = min(old.start, first.start)
        made.end = max(old.end, last.end)
        let whole = isWhole(cue, in: parts)
        let timed = isTimed(cue)
        let audible = timed ? heard(cue, in: parts) : []
        if bare(old.text) == bare(cue.text) {
            made.words = timed ? audible.map { placed(cue.words[$0], in: parts) } : (whole ? cue.words.map { placed($0, in: parts) } : [])
            made.cutTimed = timed && audible.count == cue.words.count
            if whole { made.cutReview = cue.cutReview }
            return made
        }
        // 切ったときに言葉を外しただけの文か(手で直した文は、言葉の時刻と合わないので cutTimed が消えている)
        let earlier = timed ? heard(cue, in: parts.filter { $0 != added }) : []
        guard timed, old.cutTimed, let known = indices(of: old.words, in: cue, near: earlier) else {
            // 字幕の途中に入ったときは、その後ろの言葉をずらす
            if old.start < added.start - 0.01, old.end > added.start + 0.01 {
                let length = added.end - added.start
                made.words = old.words.map {
                    $0.start < added.start - 0.01 ? $0 : SubtitleWord(text: $0.text, start: $0.start + length, end: $0.end + length)
                }
            }
            return made
        }
        let kept = Set(known).union(Set(audible).subtracting(earlier))
        tell(kept, of: cue, in: &made)
        let own = Dictionary(zip(known, old.words)) { first, _ in first }
        made.words = kept.sorted().compactMap { audible.contains($0) ? placed(cue.words[$0], in: parts) : own[$0] }
        made.cutTimed = true
        if kept.count == cue.words.count { made.cutReview = cue.cutReview }
        return made
    }

    /// 言葉 words が、字幕 cue の言葉の中に同じ順で並んでいれば、その番号。near: いま聞こえているはずの言葉の番号
    private static func indices(of words: [SubtitleWord], in cue: SubtitleCue, near: [Int]) -> [Int]? {
        if near.map({ cue.words[$0].text }) == words.map(\.text) { return near }
        return indices(of: words, in: cue.words)
    }

    private static func indices(of words: [SubtitleWord], in whole: [SubtitleWord]) -> [Int]? {
        var result: [Int] = []
        var next = 0
        for word in words {
            guard let found = whole[next...].firstIndex(where: { $0.text == word.text }) else { return nil }
            result.append(found)
            next = found + 1
        }
        return result
    }

    /// new は、途中で切れていた字幕 old に、続きの言葉を戻したものか(old の言葉は全部残っている)
    static func isCompleted(_ old: SubtitleCue, by new: SubtitleCue) -> Bool {
        old.cutTimed && !old.words.isEmpty && indices(of: old.words, in: new.words) != nil
    }
}

/// 元の作品 before の字幕が出ていた絵を、いまの動画の中で探す
struct CaptionFootage {
    private let before: ProjectSnapshot
    private let clips: [Clip]
    private let homes: [ClipPlacement]
    private let places: [ClipPlacement]
    private let origins: [Int?]

    init(_ before: ProjectSnapshot, in present: ProjectSnapshot) {
        self.before = before
        clips = present.clips
        homes = CompositionBuilder.timelineLayout(for: before)
        places = CompositionBuilder.timelineLayout(for: present)
        origins = ClipOrigin.assign(present.clips, to: before.clips)
    }

    /// cue の絵のうち、clips[index] とひと続きに映っている所(前から順に)。middle: そのうちの clips[index] の分。
    /// others: いま付いている、ほかの字幕。手でまとめた・分けた字幕に重ならないように、そこまでにする
    func shown(_ cue: SubtitleCue, around index: Int, beside others: [SubtitleCue]) -> (parts: [CutCaption.Shown], middle: CutCaption.Shown)? {
        guard let middle = part(cue, index) else { return nil }
        let lower = others.filter { $0.start < middle.start - 0.01 }.map { min($0.end, middle.start) }.max() ?? -Double.infinity
        let upper = others.filter { $0.end > middle.end + 0.01 }.map { max($0.start, middle.end) }.min() ?? Double.infinity
        var parts = [middle]
        var i = index - 1
        while let next = part(cue, i)?.within(lower, upper), next.to <= parts[0].from + 0.05, abs(parts[0].start - next.end) < 0.15 {
            parts.insert(next, at: 0)
            i -= 1
        }
        i = index + 1
        while let next = part(cue, i)?.within(lower, upper), let last = parts.last,
              next.from >= last.to - 0.05, abs(next.start - last.end) < 0.15 {
            parts.append(next)
            i += 1
        }
        return (parts, middle)
    }

    private func part(_ cue: SubtitleCue, _ i: Int) -> CutCaption.Shown? {
        guard clips.indices.contains(i), places.indices.contains(i), let origin = origins[i],
              before.clips.indices.contains(origin), homes.indices.contains(origin) else { return nil }
        let clip = clips[i], home = before.clips[origin]
        let lower = max(clip.startTime, home.startTime)
        let upper = min(clip.endTime, home.endTime)
        guard upper - lower > 0.005 else { return nil }
        let there = home.shownOutputRange(from: lower, to: upper)
        let here = clip.shownOutputRange(from: lower, to: upper)
        let whole = CutCaption.Shown(from: homes[origin].start + there.start, to: homes[origin].start + there.end,
                                     start: places[i].start + here.start, end: places[i].start + here.end)
        let from = max(whole.from, cue.start)
        let to = min(whole.to, cue.end)
        guard to - from > 0.01 else { return nil }
        return CutCaption.Shown(from: from, to: to, start: whole.place(from), end: whole.place(to))
    }
}
