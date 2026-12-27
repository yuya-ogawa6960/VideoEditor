import SwiftUI
import NaturalLanguage

// =====================================================================
// キャプションを 2 つに分ける(字幕の一覧の「分ける」から開く)。
// 文を言葉に分けて並べ、分けたい所の後ろの言葉をタップすると、そこで分かれる(確認の手順は無い。
// 間違えたら一覧の「次とつなげる」で戻せる)。再生位置がキャプションの中なら「再生位置で分ける」も出す。
// 言葉の区切りは、単語の時刻があればその区切り、無ければ NLTokenizer の単語(助詞は前の言葉に付ける)。
// どちらでも足りないときのために「1 文字ずつ選ぶ」に切り替えられる。
// 前は「時刻や分割を直す」の画面で文字カーソルを置いてから「ここで分割」を押す必要があり、見つけにくかった。
// 分けた時刻は、単語の時刻があればそこから(単語の途中は割合で)、無ければ文字数の割合で決める。
// 訳文も本文の文字数の比で 2 つに分ける(splitTranslation)。
// 編集画面で選んだ字幕を再生位置で切るとき(EditorProject.splitSubtitle)も、同じ区切りと分け方を使う。
// =====================================================================

/// 一覧の「分ける」で開く対象
struct CaptionSplitRequest: Identifiable {
    let id: UUID
}

enum CaptionSplit {
    /// 分けたあとのそれぞれのいちばん短い長さ(秒)
    static let minimumLength: Double = 0.2

    /// 選べる区切りの 1 つ分(text は表示する文字、offset は文の先頭からの文字数、time はこの区切りの前で分けたときの時刻)
    struct Segment: Identifiable, Equatable {
        let id: Int
        let text: String
        let offset: Int
        let time: Double?
    }

    /// 文の区切り。単語の時刻があり、文の中に順番どおりに見つかれば単語ごと(時刻つき)、
    /// そうでなければ NLTokenizer の言葉ごと、それも無理なら 1 文字ずつ。fine なら必ず 1 文字ずつ
    static func segments(for cue: SubtitleCue, fine: Bool = false) -> [Segment] {
        let chars = Array(cue.text)
        guard !chars.isEmpty else { return [] }
        let byWords = wordSegments(cue: cue, chars: chars)
        if !fine {
            if let byWords { return byWords }
            if let byPhrases = phraseSegments(chars: chars) { return byPhrases }
        }
        // 1 文字ずつ。単語の時刻があれば、単語の中は割合でならして時刻を付ける
        return chars.enumerated().map { index, c in
            Segment(id: index, text: String(c), offset: index,
                    time: index == 0 ? nil : byWords.flatMap { interpolatedTime(offset: index, in: $0, cue: cue, count: chars.count) })
        }
    }

    /// 1 文字ずつ選べる意味があるか(言葉ごとの区切りと同じなら切り替えは出さない)
    static func hasFinerSegments(for cue: SubtitleCue) -> Bool {
        segments(for: cue).count < cue.text.count
    }

    /// offset 文字目の時刻(単語ごとの区切りの間を文字数の割合でならす)
    private static func interpolatedTime(offset: Int, in words: [Segment], cue: SubtitleCue, count: Int) -> Double? {
        guard let k = words.lastIndex(where: { $0.offset <= offset }) else { return nil }
        let fromOffset = words[k].offset
        let fromTime = words[k].time ?? cue.start
        let toOffset = k + 1 < words.count ? words[k + 1].offset : count
        let toTime = k + 1 < words.count ? (words[k + 1].time ?? cue.end) : cue.end
        guard toOffset > fromOffset, toTime >= fromTime else { return nil }
        return fromTime + (toTime - fromTime) * Double(offset - fromOffset) / Double(toOffset - fromOffset)
    }

    /// NLTokenizer の単語ごとの区切り(時刻なし)。ひらがな 1〜2 文字の言葉(助詞・語尾)は前の言葉に付けて、
    /// 「私は」「今が」のようなまとまりにする。句読点や空白は前の言葉に付く。2 つ以上に分けられなければ nil
    private static func phraseSegments(chars: [Character]) -> [Segment]? {
        let text = String(chars)
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        if text.unicodeScalars.contains(where: { (0x3040...0x30FF).contains($0.value) || (0x4E00...0x9FFF).contains($0.value) }) {
            tokenizer.setLanguage(.japanese)
        }
        var starts: [Int] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let token = text[range]
            let isParticle = token.count <= 2 && token.unicodeScalars.allSatisfy { (0x3040...0x309F).contains($0.value) || $0.value == 0x30FC }
            if starts.isEmpty || !isParticle {
                starts.append(text.distance(from: text.startIndex, to: range.lowerBound))
            }
            return true
        }
        guard starts.count >= 2 else { return nil }
        var result: [Segment] = []
        for (k, start) in starts.enumerated() {
            let from = k == 0 ? 0 : start
            let to = k + 1 < starts.count ? starts[k + 1] : chars.count
            guard to > from else { continue }
            result.append(Segment(id: result.count, text: String(chars[from..<to]), offset: from, time: nil))
        }
        return result.count >= 2 ? result : nil
    }

    private static func wordSegments(cue: SubtitleCue, chars: [Character]) -> [Segment]? {
        let words = cue.words.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard words.count >= 2 else { return nil }
        let lowered = chars.map { Character($0.lowercased()) }
        var starts: [(offset: Int, time: Double)] = []
        var cursor = 0
        for word in words {
            let target = Array(word.text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
            guard !target.isEmpty else { continue }
            var found: Int? = nil
            var i = cursor
            while i + target.count <= lowered.count {
                if Array(lowered[i..<(i + target.count)]) == target {
                    found = i
                    break
                }
                i += 1
            }
            guard let start = found else { return nil }
            starts.append((offset: start, time: word.start))
            cursor = start + target.count
        }
        guard starts.count >= 2 else { return nil }
        var result: [Segment] = []
        for (k, start) in starts.enumerated() {
            // 最初の単語の前の文字(「「」など)は最初の区切りに含める
            let from = k == 0 ? 0 : start.offset
            let to = k + 1 < starts.count ? starts[k + 1].offset : chars.count
            guard to > from else { continue }
            result.append(Segment(id: result.count, text: String(chars[from..<to]), offset: from, time: result.isEmpty ? nil : start.time))
        }
        return result.count >= 2 ? result : nil
    }

    /// 訳文を、分けた本文の文字数の比で 2 つに分ける(言葉の切れ目で切る。SubtitleTranslationGrouping.distribute)。
    /// 訳文が無い・言葉の切れ目が無い(1 語だけの訳文。途中で切ると読めなくなる)ときは nil = 今までどおり前半に残す
    static func splitTranslation(_ translation: String?, firstCount: Int, secondCount: Int) -> (head: String, tail: String)? {
        let text = (translation ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        // このアプリの訳文は日本語か英語。日本語は文節、それ以外は空白で切る
        let japanese = SubtitleRenderer.containsJapanese(text)
        if japanese {
            // 言葉が 2 つ以上あるときだけ(distribute は切れ目が無いと文字の途中で切る)
            let tokenizer = NLTokenizer(unit: .word)
            tokenizer.string = text
            tokenizer.setLanguage(.japanese)
            var tokenCount = 0
            tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { _, _ in
                tokenCount += 1
                return tokenCount < 2
            }
            guard tokenCount >= 2 else { return nil }
        } else {
            guard text.contains(where: { $0.isWhitespace }) else { return nil }
        }
        let pieces = SubtitleTranslationGrouping.distribute(text, weights: [max(1, firstCount), max(1, secondCount)],
                                                            targetIsEnglish: !japanese)
        guard pieces.count == 2, !pieces[0].isEmpty, !pieces[1].isEmpty else { return nil }
        return (head: pieces[0], tail: pieces[1])
    }

    /// offset 文字目の前で分けた 2 件。time があればその時刻、無ければ文字数の割合で分ける。分けられなければ nil。
    /// 前半は同じ id のまま。訳文も本文の文字数の比で 2 つに分ける(前は前半に全文が残り、後半は訳文が無くなって、
    /// 「表示」が訳文のとき後半だけ元の言語で出ていた)
    static func split(_ c: SubtitleCue, at offset: Int, time: Double?) -> (head: SubtitleCue, tail: SubtitleCue)? {
        let chars = Array(c.text)
        guard c.duration >= minimumLength * 2, offset > 0, offset < chars.count else { return nil }
        let first = String(chars[..<offset]).trimmingCharacters(in: .whitespacesAndNewlines)
        let second = String(chars[offset...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !first.isEmpty, !second.isEmpty else { return nil }
        let weight = Double(first.count) / Double(first.count + second.count)
        var boundary = time ?? (c.start + c.duration * weight)
        boundary = min(max(boundary, c.start + minimumLength), c.end - minimumLength)

        var head = c
        head.text = first
        head.end = boundary
        var tail = SubtitleCue(start: boundary, end: c.end, text: second)
        tail.bilingual = c.bilingual
        tail.copyAppearance(from: c)
        if let translation = splitTranslation(c.translatedText, firstCount: first.count, secondCount: second.count) {
            head.translatedText = translation.head
            tail.translatedText = translation.tail
        }
        if !c.words.isEmpty {
            // 単語の時刻は境目で分ける(はみ出す分は境目にそろえる)
            head.words = c.words.filter { $0.start < boundary - 0.001 }.map { word in
                var w = word
                w.end = min(w.end, boundary)
                return w
            }
            tail.words = c.words.filter { $0.start >= boundary - 0.001 }.map { word in
                var w = word
                w.start = max(w.start, boundary)
                return w
            }
            if head.words.isEmpty { head.words = SubtitleWordTiming.distribute(text: first, start: head.start, end: head.end) }
            if tail.words.isEmpty { tail.words = SubtitleWordTiming.distribute(text: second, start: tail.start, end: tail.end) }
        }
        return (head, tail)
    }

    /// time(再生位置)に近い区切り。区間の外なら nil
    static func segmentIndex(near time: Double, in cue: SubtitleCue, segments: [Segment]) -> Int? {
        guard time > cue.start + minimumLength, time < cue.end - minimumLength, segments.count >= 2 else { return nil }
        let total = Double(cue.text.count)
        var best: Int? = nil
        var bestDistance = Double.greatestFiniteMagnitude
        for k in 1..<segments.count {
            let t = segments[k].time ?? (cue.start + cue.duration * Double(segments[k].offset) / max(1, total))
            let distance = abs(t - time)
            if distance < bestDistance {
                bestDistance = distance
                best = k
            }
        }
        return best
    }
}

extension EditorProject {
    /// 字幕を再生位置(出力タイムラインの秒)で 2 つに切る。前側は同じ id のまま。戻り値は後ろ側の id(切れなければ nil)。
    /// 文は、再生位置にいちばん近い言葉の切れ目で分ける(「字幕を分ける」の「再生位置で分ける」と同じ選び方。言葉が 1 つだけなら文字の切れ目)。
    /// 時刻は time ちょうどで切る(タイムラインの切れ目が再生ヘッドの所に来て、後ろ側が再生位置から始まるように)。
    /// どちらの側も CaptionSplit.minimumLength(0.2 秒)は残すので、端から 0.2 秒より近いときだけ、その分内側で切る。
    /// 端から 0.1 秒以内・字幕が短すぎる(約 0.4 秒以下)・文が 1 文字で分けられないときは何も変えずに nil。
    /// 単語の時刻・訳文・字幕ごとの置き場所は CaptionSplit.split と同じ扱い。履歴・トースト・選択には触らない(呼び出し側で行う)
    @discardableResult
    func splitSubtitle(id: UUID, at time: Double) -> UUID? {
        guard let i = subtitles.firstIndex(where: { $0.id == id }) else { return nil }
        let cue = subtitles[i]
        guard time > cue.start + 0.1, time < cue.end - 0.1 else { return nil }
        let low = cue.start + CaptionSplit.minimumLength
        let high = cue.end - CaptionSplit.minimumLength
        guard high - low > 0.01 else { return nil }
        let cut = min(max(time, low + 0.001), high - 0.001)

        let segments = CaptionSplit.segments(for: cue)
        guard let k = CaptionSplit.segmentIndex(near: cut, in: cue, segments: segments), k < segments.count else { return nil }
        let segment = segments[k]
        // 単語の時刻がある切れ目は、まずその時刻で分ける(単語が、文と同じ側に入るように)。そのあと切れ目を再生位置へ動かす。
        // 最初から再生位置で分けると、切れ目の言葉が再生位置より少し前に始まるとき、その単語だけ前側に残って文と合わなくなる
        guard var parts = CaptionSplit.split(cue, at: segment.offset, time: segment.time ?? cut) else { return nil }
        if abs(parts.head.end - cut) > 0.0005 {
            parts.head.end = cut
            parts.tail.start = cut
            // 単語の時刻は、はみ出す分だけ切れ目にそろえる(CaptionSplit.split と同じ。ほかの単語の時刻は変えない)
            parts.head.words = parts.head.words.map { word -> SubtitleWord in
                var w = word
                w.start = min(w.start, cut)
                w.end = min(w.end, cut)
                return w
            }
            parts.tail.words = parts.tail.words.map { word -> SubtitleWord in
                var w = word
                w.start = max(w.start, cut)
                w.end = max(w.end, cut)
                return w
            }
        }
        subtitles[i] = parts.head
        subtitles.insert(parts.tail, at: i + 1)
        sortSubtitles()
        return parts.tail.id
    }
}

/// 分けたい所をタップして選ぶ画面(タップしたら、そこで分かれて閉じる)
struct CaptionSplitSheet: View {
    let cue: SubtitleCue
    let playheadTime: Double
    let onSplit: (_ offset: Int, _ time: Double?) -> Void

    @Environment(\.dismiss) private var dismiss
    /// 1 文字ずつ選ぶ(言葉ごとの区切りでは足りないとき)
    @State private var fine = false

    private var segments: [CaptionSplit.Segment] { CaptionSplit.segments(for: cue, fine: fine) }
    private var canSplit: Bool { cue.duration >= CaptionSplit.minimumLength * 2 && segments.count >= 2 }
    /// 再生位置に近い区切り(再生位置がこのキャプションの中のときだけ)
    private var playheadSegment: Int? {
        CaptionSplit.segmentIndex(near: playheadTime, in: cue, segments: segments)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if canSplit {
                        Text("2 つ目の頭にしたい言葉をタップすると、そこで分かれます。")
                            .font(.subheadline)
                            .foregroundStyle(VM.Palette.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        EditorChipFlowLayout(spacing: fine ? 2 : 4, lineSpacing: 8) {
                            ForEach(segments) { segment in
                                segmentButton(segment)
                            }
                        }
                        if let k = playheadSegment, k < segments.count {
                            Button {
                                split(at: k)
                            } label: {
                                Label("再生位置で分ける", systemImage: "scissors")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(VM.Palette.accent)
                            .foregroundStyle(VM.Palette.onAccent)
                        }
                        if fine || CaptionSplit.hasFinerSegments(for: cue) {
                            Button {
                                fine.toggle()
                            } label: {
                                Label(fine ? LocalizedStringKey("言葉ごとに選ぶ") : LocalizedStringKey("1 文字ずつ選ぶ"),
                                      systemImage: fine ? "text.word.spacing" : "character.cursor.ibeam")
                            }
                            .font(.subheadline)
                        }
                        Text("間違えたら、一覧の右上の「元に戻す」で戻せます。")
                            .font(.caption)
                            .foregroundStyle(VM.Palette.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("この字幕は短すぎるため分けられません。")
                            .font(.subheadline)
                            .foregroundStyle(VM.Palette.textSecondary)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .vmListBackground()
            .navigationTitle("字幕を分ける")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func split(at k: Int) {
        guard k > 0, k < segments.count else { return }
        onSplit(segments[k].offset, segments[k].time)
        dismiss()
    }

    private func segmentButton(_ segment: CaptionSplit.Segment) -> some View {
        // 再生位置に近い区切りには、はさみの印を付けておく(「再生位置で分ける」で切れる所)
        let isPlayhead = playheadSegment == segment.id
        return Button {
            split(at: segment.id)
        } label: {
            HStack(spacing: 3) {
                if isPlayhead {
                    Image(systemName: "scissors")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(VM.Palette.accent)
                }
                Text(segment.text)
                    .font(.title3)
                    .foregroundStyle(segment.id == 0 ? VM.Palette.textSecondary : VM.Palette.textPrimary)
            }
            .padding(.horizontal, fine ? 5 : 8)
            .padding(.vertical, 8)
            .frame(minWidth: fine ? 30 : 36, minHeight: 40)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isPlayhead ? VM.Palette.accent.opacity(0.15) : VM.Palette.surfaceRaised))
        }
        .buttonStyle(.plain)
        .disabled(segment.id == 0)
    }
}
