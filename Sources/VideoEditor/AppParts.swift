import Foundation

import NaturalLanguage



struct SubtitleWord: Equatable {
    var text: String
    /// 出力タイムライン上の秒
    var start: Double
    var end: Double
}

struct RemovedSubtitleFillers: Equatable {
    var words: [SubtitleWord]
    var cueStart: Double
    var cueEnd: Double
}

struct SubtitleCue: Identifiable, Equatable {
    var id = UUID()
    var start: Double
    var end: Double
    var text: String {
        didSet { if text != oldValue { cutTimed = false } }
    }
    var translatedText: String? = nil
    /// 単語ごとの時刻(カラオケ風字幕用)。空なら不明
    var words: [SubtitleWord] = [] {
        didSet {
            if cutTimed, oldValue != words { cutTimed = false }
        }
    }
    /// 前の版の「＋訳」の印(原文と訳を 2 行で出す)。今は表示に使わない: 「表示」(原文 / 訳文 / 両方)の選択が優先。
    /// 前に保存した印は、読み込むときに「両方」へ移して外す(ProjectStore.makeSnapshotHoldingUnresolved)
    var bilingual: Bool = false
    /// 音声認識の自信が低かった言葉(要確認。直して文から消えれば出なくなる。CaptionIssues.swift)
    var doubtfulWords: [String] = []
    /// 要確認の印を「問題なし」で消した
    var issueDismissed: Bool = false
    var cutTimed = false
    var cutReview = false
    /// 自動字幕が本文から取り除いた言いよどみの時刻(言いよどみカットの候補。プロジェクトには保存しない)
    var removedFillers: RemovedSubtitleFillers? = nil
    /// この字幕だけの置き場所(映像の中での、字幕のかたまりの中心。0〜1、左上が原点)。nil なら字幕デザインの位置(上・中央・下)。
    /// プレビューで字幕をドラッグすると入る(1.12.116。SubtitleRenderer.positioned が合成とプレビューの枠の両方で使う)
    var placement: Double? = nil

    /// この字幕だけの見た目。nil のときは作品全体の設定を使う。
    var individualStyle: String? = nil

    /// 原文・訳文の表示もこの字幕だけ指定するか。
    /// 色や大きさを変えただけでは翻訳の表示を固定しない。
    var ownsDisplayMode: Bool = false

    var duration: Double { max(0, end - start) }

    /// プレビュー・書き出し・選択枠で同じ設定を使う。
    

    /// この字幕だけのデザインを書き込む。
    

    /// この字幕だけ原文・訳文の表示を指定する。
    

    /// 分割した字幕などへ見た目を引き継ぐ。
    mutating func copyAppearance(from source: SubtitleCue) {
        individualStyle = source.individualStyle
        ownsDisplayMode = source.individualStyle != nil && source.ownsDisplayMode
        placement = source.placement
    }

    /// 前の字幕の個別設定を優先する。
    /// 後ろの字幕だけに設定があるときは、その設定を残す。
    mutating func inheritMergedAppearance(from other: SubtitleCue) {
        if individualStyle == nil, other.individualStyle != nil {
            individualStyle = other.individualStyle
            ownsDisplayMode = other.ownsDisplayMode
        }
        if placement == nil {
            placement = other.placement
        }
    }

    mutating func resetIndividualAppearance() {
        individualStyle = nil
        ownsDisplayMode = false
        placement = nil
    }

    /// 表示モードに応じた行(上から順)。空なら表示しない
    
}

enum TranscriptionLanguage: String, CaseIterable, Identifiable {
    case japanese = "ja-JP"
    case english = "en-US"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .japanese: return String(localized: "日本語")
        case .english: return String(localized: "英語")
        }
    }

    var locale: Locale { Locale(identifier: rawValue) }

    /// 翻訳フレームワーク用の言語コード("ja" / "en")
    var languageCode: String {
        switch self {
        case .japanese: return "ja"
        case .english: return "en"
        }
    }
}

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

enum TranscriptEditor {
    private static let leadingTrash: Set<Character> = ["、", "，", ",", "。", ".", "；", ";", "：", ":", " "]
static func hasEstimatedWordTimings(_ words: [SubtitleWord]) -> Bool {
        guard words.count >= 3 else { return false }
        var rates: [Double] = []
        rates.reserveCapacity(words.count)
        for (i, word) in words.enumerated() {
            let length = word.end - word.start
            guard length > 0 else { return false }
            if i + 1 < words.count, abs(words[i + 1].start - word.end) > 0.0005 { return false }
            rates.append(length / Double(max(1, word.text.count)))
        }
        let mean = rates.reduce(0, +) / Double(rates.count)
        guard mean > 0 else { return false }
        // 推定の値は計算の誤差しか違わない(認識結果の時刻はコマ単位に丸められていて、ここまでそろうことはまずない)
        return rates.allSatisfy { abs($0 - mean) <= mean * 0.002 + 0.00002 }
    }
static func textRemovingWords(_ text: String, words: [SubtitleWord], removed: Set<Int>) -> String {
        var cursor = text.startIndex
        var cuts: [Range<String.Index>] = []
        for (index, word) in words.enumerated() {
            let token = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty else { continue }
            guard let found = text.range(of: token, range: cursor..<text.endIndex) else {
                return joined(words.enumerated().filter { !removed.contains($0.offset) }.map { $0.element })
            }
            if removed.contains(index) {
                var lower = found.lowerBound
                var upper = found.upperBound
                // 後ろの空白(英語など)も一緒に消す。文末なら前の空白を消す
                if upper < text.endIndex, text[upper] == " " {
                    upper = text.index(after: upper)
                } else if lower > text.startIndex, text[text.index(before: lower)] == " " {
                    lower = text.index(before: lower)
                }
                // 直前に消す範囲と重ならないようにする
                if let last = cuts.last, lower < last.upperBound { lower = last.upperBound }
                if lower < upper { cuts.append(lower..<upper) }
            }
            cursor = found.upperBound
        }
        var result = text
        for range in cuts.reversed() {
            result.removeSubrange(range)
        }
        return trimmedEdges(result)
    }
static func joined(_ words: [SubtitleWord]) -> String {
        var result = ""
        for word in words {
            let token = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty else { continue }
            if let last = result.last, let first = token.first, needsSpace(between: last, and: first) {
                result.append(" ")
            }
            result.append(token)
        }
        return trimmedEdges(result)
    }
static func needsSpace(between last: Character, and first: Character) -> Bool {
        if last.isWhitespace || first.isWhitespace { return false }
        if isCJK(last) || isCJK(first) { return false }
        // 閉じる記号・句読点の前と、開く記号のあとは詰める
        if ",.!?;:)]}%…”".contains(first) { return false }
        if "([{“¿¡".contains(last) { return false }
        return true
    }
static func trimmedEdges(_ text: String) -> String {
        var result = Substring(text.trimmingCharacters(in: .whitespacesAndNewlines))
        while let first = result.first, leadingTrash.contains(first) {
            result = result.dropFirst()
        }
        return String(result).trimmingCharacters(in: .whitespacesAndNewlines)
    }
static func isCJK(_ c: Character) -> Bool {
        for scalar in c.unicodeScalars {
            switch scalar.value {
            case 0x3000...0x303F, 0x3040...0x30FF, 0x31F0...0x31FF, 0x3400...0x4DBF, 0x4E00...0x9FFF,
                 0xF900...0xFAFF, 0xFF00...0xFFEF:
                return true
            default:
                continue
            }
        }
        return false
    }
}

enum TranscriptionTokenUtilities {
    /// NLTokenizer の単語に直後の句読点・記号を付けた断片列。language は "ja" / "en" など
    static func wordPieces(_ text: String, language: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        tokenizer.setLanguage(language.lowercased().hasPrefix("ja") ? .japanese : .english)
        var ranges: [Range<String.Index>] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            ranges.append(range)
            return true
        }
        guard !ranges.isEmpty else { return [] }
        var pieces: [String] = []
        for (i, range) in ranges.enumerated() {
            let lower = (i == 0) ? text.startIndex : range.lowerBound
            let upper = (i + 1 < ranges.count) ? ranges[i + 1].lowerBound : text.endIndex
            guard lower < upper else { continue }
            let piece = String(text[lower..<upper]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !piece.isEmpty { pieces.append(piece) }
        }
        return pieces
    }

    /// text を単語断片に分け、start〜end を文字数比で配分したトークン列を返す
    static func distributeEvenly(text: String, start: Double, end: Double, language: String) -> [TimedToken] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let safeEnd = max(start, end)
        let pieces = wordPieces(trimmed, language: language)
        guard !pieces.isEmpty else { return [TimedToken(text: trimmed, start: start, end: safeEnd)] }
        let weights = pieces.map { Double(max(1, $0.count)) }
        let total = max(1, weights.reduce(0, +))
        let span = safeEnd - start
        var cursor = start
        var result: [TimedToken] = []
        result.reserveCapacity(pieces.count)
        for (i, piece) in pieces.enumerated() {
            let pieceEnd = (i == pieces.count - 1) ? safeEnd : min(safeEnd, cursor + span * weights[i] / total)
            result.append(TimedToken(text: piece, start: cursor, end: pieceEnd))
            cursor = pieceEnd
        }
        return result
    }
}

enum SubtitleRenderer {
static func containsJapanese(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            let v = scalar.value
            return (0x3000...0x30FF).contains(v)
                || (0x3400...0x4DBF).contains(v)
                || (0x4E00...0x9FFF).contains(v)
                || (0xFF61...0xFF9F).contains(v)
        }
    }
}

enum SubtitlePolisher {}

extension String {
    init(localized value: String) { self = value }
}
