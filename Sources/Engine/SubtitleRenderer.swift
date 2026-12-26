import Foundation
import UIKit
import CoreImage
import NaturalLanguage

// =====================================================================
// SubtitleRenderer: 字幕テキスト → 配置済み CIImage(キャッシュ付き・スレッドセーフ)
//
// テンプレート(SubtitleStyle.template):
//   plain         従来どおり(縁取り or 背景)
//   glow          ぷっくり: 強調色の太い縁と、同じ色のやわらかい光。出た瞬間に少しふくらむ
//   karaoke       現在時刻までの単語を highlightColor で
//   boxPop        現在の単語を色付きの角丸ボックスで(登場時に少し大きく)
//   outlineBig    太い縁取り・大きめ
//   pillHighlight 現在の単語の後ろに丸い帯
//   typewriter    文字が順に現れる(単語タイミングがあればそれに合わせ、無ければ cue の長さから)
// 出るときの音が「1文字ずつぽこぽこ」(SubtitleStyle.revealsLetters)なら、単語ごとの描き方以外では、
// 音と同じ間隔で 1 文字ずつ出す(CaptionSound.visibleLetters)。
// 単語タイミング(cue.words)が無いときは、karaoke・boxPop・pillHighlight は文字数に比例した時刻を
// その場で作って使う(SubtitleWordTiming.distribute。結果はキャッシュ)。
// 「表示」が訳文で 1 行目が訳文のときも、訳文を言葉に分けて同じように時刻を作る(本文の単語の時刻は訳文に合わないため)。
// 配置: 縦の画面(高さが幅の 1.2 倍より大きい)では、上下を SNS のボタン・説明文にかからない高さにし、
// 横幅も右のボタン列を避けて狭める(PacingAnalyzer の VerticalSafeArea とそろえる)。
// 描画結果は「表示状態」(何単語目まで、など)ごとにキャッシュするので、毎フレームの再描画は起きない。
//
// 改行(全テンプレート共通、breakText):
//   - 1 行に収まれば 1 行。収まらなければ最大 2 行に、見た目の中央付近(1 行目がやや短いか同じ)で改行
//   - 改行位置の優先度: 、。の後 → 助詞の後(NLTokenizer の単語境界)→ 任意の単語境界。単語の途中では切らない
//     英語は空白で同様にバランスを取る
//   - 禁則: 行頭に 、。ー」っ ゃ などを置かない / 行末に 「『（【 を置かない
//   - 2 行でも幅に収まらなければフォントを 80% まで縮小し、それでも無理なら 3 行目を使う
//   - 各行は中央揃え。カラオケ系(単語ボックス)も同じ行の割り当て(文字位置で 1 行目 / 2 行目)を使う
//   - 表示用に字幕末尾の「。」は省く(途中の句読点は残す)
// =====================================================================

enum SubtitleRenderer {

    /// NSCache 自体がスレッドセーフ
    private static let cache: NSCache<NSString, CIImage> = {
        let c = NSCache<NSString, CIImage>()
        c.countLimit = 160
        // 1 文字ずつ出す字幕は 1 件で何十枚にもなるので、合計の大きさでも上限を付ける
        c.totalCostLimit = 160 * 1024 * 1024
        return c
    }()

    // MARK: - 公開 API

    /// Image already positioned inside a canvas of renderSize (CoreImage coords, origin bottom-left).
    /// 従来 API(単語タイミングなし = plain 相当)
    static func image(lines: [String], style: SubtitleStyle, renderSize: CGSize) -> CIImage? {
        image(lines: lines, words: [], originalText: "", time: 0, cueStart: 0, cueEnd: 0,
              style: style, renderSize: renderSize)
    }

    /// テンプレート対応版。words は cue.words(出力タイムライン秒)、originalText は cue.text、
    /// time は現在の出力時刻。配置済み(左下原点)の CIImage を返す
    static func image(lines: [String],
                      words: [SubtitleWord],
                      originalText: String,
                      time: Double,
                      cueStart: Double,
                      cueEnd: Double,
                      style: SubtitleStyle,
                      renderSize: CGSize) -> CIImage? {
        // 改行は描画側で決め直す(既存の改行は空白扱い)。末尾の「。」は表示しない
        let cleaned = lines
            .map { strippingFinalPeriod(flattened($0)) }
            .filter { !$0.isEmpty }
        guard !cleaned.isEmpty, renderSize.width >= 2, renderSize.height >= 2 else { return nil }

        let state = displayState(lines: cleaned, words: words, originalText: originalText,
                                 time: time, cueStart: cueStart, cueEnd: cueEnd, style: style)
        let key = cacheKey(lines: cleaned, style: style, renderSize: renderSize, state: state)
        if let cached = cache.object(forKey: key) {
            return cached
        }
        guard let rendered = render(lines: cleaned, state: state, style: style, renderSize: renderSize) else { return nil }
        cache.setObject(rendered, forKey: key, cost: Int(rendered.extent.width * rendered.extent.height * 4))
        return rendered
    }

    /// ぷっくり: 出た瞬間に、まん中から「ぷくっ」とふくらませる(1 文字ずつ出すときは文字ごとにふくらむので、全体は動かさない)。
    /// 置き場所を決めたあとにかける(先にかけると、映像の端に合わせるときに位置が動いて見える)
    private static func popping(_ image: CIImage, style: SubtitleStyle, time: Double,
                                cueStart: Double, cueEnd: Double) -> CIImage {
        guard style.template == .glow, !style.revealsLetters, cueEnd > cueStart else { return image }
        let scale = CGFloat(PuffyCaption.popScale(elapsed: time - cueStart))
        guard scale != 1 else { return image }
        let center = CGPoint(x: image.extent.midX, y: image.extent.midY)
        return image.transformed(by: CGAffineTransform(translationX: center.x, y: center.y)
            .scaledBy(x: scale, y: scale)
            .translatedBy(x: -center.x, y: -center.y))
    }

    // MARK: - 置き場所(黒帯のずらし・字幕ごとの位置)

    /// image(...) に最後の置き場所まで反映した絵。合成(VideoCompositor)とプレビューの枠(PreviewGestureOverlay)が同じ計算を使う。
    /// 字幕ごとの置き場所(SubtitleCue.placement)があればそこへ。なければ、字幕デザインの 上・下 をシネスコ黒帯の内側へずらし、
    /// プレビューのドラッグで決めた字幕全体のずれ(SubtitleStyle.offsetX / offsetY)を足す(映像の外へは出さない)
    static func positioned(lines: [String],
                           words: [SubtitleWord],
                           originalText: String,
                           time: Double,
                           cueStart: Double,
                           cueEnd: Double,
                           style: SubtitleStyle,
                           renderSize: CGSize,
                           letterboxBar: CGFloat,
                           placement: NormalizedPoint?) -> CIImage? {
        guard var result = image(lines: lines, words: words, originalText: originalText, time: time,
                                 cueStart: cueStart, cueEnd: cueEnd, style: style, renderSize: renderSize) else { return nil }
        if let placement {
            return popping(placed(result, at: placement, canvasSize: renderSize), style: style, time: time,
                           cueStart: cueStart, cueEnd: cueEnd)
        }
        if letterboxBar > 0 {
            switch style.position {
            case .bottom:
                result = result.transformed(by: CGAffineTransform(translationX: 0, y: letterboxBar))
            case .top:
                result = result.transformed(by: CGAffineTransform(translationX: 0, y: -letterboxBar))
            case .center:
                break
            }
        }
        if style.hasOffset {
            result = shifted(result, dx: style.offsetX, dy: style.offsetY, canvasSize: renderSize)
        }
        return popping(result, style: style, time: time, cueStart: cueStart, cueEnd: cueEnd)
    }

    /// 字幕の絵を映像の幅・高さの割合 (dx, dy) だけずらす(右・下が正)。かたまりが映像からはみ出さないよう内側に収める
    static func shifted(_ image: CIImage, dx: Double, dy: Double, canvasSize: CGSize) -> CIImage {
        let extent = image.extent
        guard !extent.isInfinite, !extent.isEmpty, canvasSize.width > 0, canvasSize.height > 0,
              dx.isFinite, dy.isFinite else { return image }
        // CoreImage は左下が原点なので、下へのずれは y を減らす
        var x: CGFloat = extent.minX + CGFloat(dx) * canvasSize.width
        var y: CGFloat = extent.minY - CGFloat(dy) * canvasSize.height
        x = min(max(x, 0), max(0, canvasSize.width - extent.width))
        y = min(max(y, 0), max(0, canvasSize.height - extent.height))
        return image.transformed(by: CGAffineTransform(translationX: x.rounded() - extent.minX,
                                                       y: y.rounded() - extent.minY))
    }

    /// 配置済みの字幕の絵を、かたまりの中心が placement(0〜1、左上が原点)に来るように動かす。映像からはみ出さないよう内側に収める
    static func placed(_ image: CIImage, at placement: NormalizedPoint, canvasSize: CGSize) -> CIImage {
        let extent = image.extent
        guard !extent.isInfinite, !extent.isEmpty, canvasSize.width > 0, canvasSize.height > 0,
              placement.x.isFinite, placement.y.isFinite else { return image }
        let centerX: CGFloat = CGFloat(placement.x) * canvasSize.width
        // CoreImage は左下が原点
        let centerY: CGFloat = (1 - CGFloat(placement.y)) * canvasSize.height
        var x: CGFloat = centerX - extent.width / 2
        var y: CGFloat = centerY - extent.height / 2
        x = min(max(x, 0), max(0, canvasSize.width - extent.width))
        y = min(max(y, 0), max(0, canvasSize.height - extent.height))
        return image.transformed(by: CGAffineTransform(translationX: x.rounded() - extent.minX,
                                                       y: y.rounded() - extent.minY))
    }

    // MARK: - 表示状態(テンプレートごとの離散的な状態)

    private enum WordMode {
        case none
        /// highlighted 個目までの単語を強調色で
        case karaoke(highlighted: Int)
        /// current 番目の単語を箱で。pop は 2 → 1 → 0 と小さくなる
        case boxPop(current: Int, pop: Int)
        case pill(current: Int)
    }

    private struct DisplayState {
        /// 1 行目を単語単位で描くときの単語列(空なら通常描画)
        var words: [String] = []
        var hasSpaces: Bool = false
        var mode: WordMode = .none
        /// タイプライターで 1 行目に表示する文字数(nil = 全部)
        var visibleCharacters: Int? = nil
        /// 1 文字ずつぽこぽこ: 見えている文字の最後の何文字が、いま出たばかりか
        var freshCharacters: Int = 0
        /// 出たばかりの文字のふくらみ具合(freshScales の何番目か)
        var freshStage: Int = 0

        /// 出たばかりの文字の大きさ(次の文字が出るまでの 0.1 秒を 3 つに分ける)
        static let freshScales: [CGFloat] = [0.72, 1.14, 0.97]

        var key: String {
            var s = ""
            switch mode {
            case .none: s = "n"
            case .karaoke(let h): s = "k\(h)"
            case .boxPop(let c, let p): s = "b\(c).\(p)"
            case .pill(let c): s = "p\(c)"
            }
            if let v = visibleCharacters { s += "|t\(v)" }
            if freshCharacters > 0 { s += "|f\(freshCharacters).\(freshStage)" }
            if !words.isEmpty { s += "|w\(words.count)\(hasSpaces)" }
            return s
        }
    }

    private static func displayState(lines: [String],
                                     words: [SubtitleWord],
                                     originalText: String,
                                     time: Double,
                                     cueStart: Double,
                                     cueEnd: Double,
                                     style: SubtitleStyle) -> DisplayState {
        var state = DisplayState()
        let template = style.template
        let first = lines[0]
        if style.revealsLetters, cueEnd > cueStart {
            // 1 文字ずつぽこぽこ: 音と同じ間隔で文字を出す(空白は文字に数えない)
            let now = CaptionSound.visibleLetters(count: CaptionSound.letterCount(first),
                                                  elapsed: time - cueStart, duration: cueEnd - cueStart)
            let shown = CaptionSound.prefixLength(of: first, letters: now.visible)
            if now.fresh > 0 {
                state.freshCharacters = shown - CaptionSound.prefixLength(of: first, letters: now.visible - now.fresh)
                state.freshStage = min(DisplayState.freshScales.count - 1,
                                       Int(now.age / CaptionSound.letterStep * Double(DisplayState.freshScales.count) + 0.0001))
            }
            state.visibleCharacters = now.fresh == 0 && shown >= first.count ? nil : shown
            return state
        }
        guard template.needsWordTimes else { return state }

        // lines と同じ整形(改行の除去・末尾の「。」の省略)をしてから比べる
        let original = strippingFinalPeriod(flattened(originalText))
        // 1 行目が本文ではない(「表示」が訳文で訳がある。吹き替えで訳文に切り替えたときも)
        let showsOtherText = !original.isEmpty && first != original
        let usesWordBoxes = template == .karaoke || template == .boxPop || template == .pillHighlight

        var sourceWords = words
        if showsOtherText {
            // 本文の単語の時刻は訳文には合わないので使わない。単語ごとのテンプレートは、出している文(訳文)を言葉に分けて
            // 字幕の時間にならす(前はここで普通の文字になり、訳文ではカラオケ・ポップ・マーカーが効かなかった)
            if usesWordBoxes, cueEnd > cueStart {
                sourceWords = fallbackWords(text: first, start: cueStart, end: cueEnd)
            } else {
                sourceWords = []
            }
        } else {
            // 単語の時刻が無いキャプションでも、単語ごとのテンプレートが効くように時刻を作る。
            // 文字を直した・字幕だけを動かしたのに単語が古いままのときも使わない(直す前の言葉が出る・ハイライトがずれるため)
            if !sourceWords.isEmpty, !originalText.isEmpty,
               !wordsFit(sourceWords, text: originalText, start: cueStart, end: cueEnd) {
                sourceWords = []
            }
            if sourceWords.isEmpty, usesWordBoxes, cueEnd > cueStart, !originalText.isEmpty {
                sourceWords = fallbackWords(text: originalText, start: cueStart, end: cueEnd)
            }
        }

        var usableWords = sourceWords.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        // 最後の単語の末尾の「。」も表示しない
        if var last = usableWords.last {
            last.text = strippingFinalPeriod(last.text)
            if last.text.isEmpty {
                usableWords.removeLast()
            } else {
                usableWords[usableWords.count - 1] = last
            }
        }
        // 1 行目が本文のときは本文の単語、訳文のときは上で訳文から作った単語なので、単語があれば 1 行目に合っている
        let wordsMatchFirstLine = !usableWords.isEmpty

        switch template {
        case .plain, .glow, .outlineBig:
            return state

        case .typewriter:
            let total = first.count
            guard total > 0 else { return state }
            var visible = total
            if wordsMatchFirstLine {
                var count = 0
                for w in usableWords {
                    let chars = w.text.count
                    if time >= w.end {
                        count += chars
                    } else if time >= w.start {
                        let span = max(w.end - w.start, 0.001)
                        count += Int(ceil((time - w.start) / span * Double(chars)))
                    }
                }
                visible = min(total, max(0, count))
            } else if cueEnd > cueStart {
                let typing = min((cueEnd - cueStart) * 0.6, 0.06 * Double(total) + 0.2)
                let progress = typing > 0 ? min(1, max(0, (time - cueStart) / typing)) : 1
                visible = min(total, max(0, Int(ceil(progress * Double(total)))))
            }
            state.visibleCharacters = visible >= total ? nil : visible
            return state

        case .karaoke, .boxPop, .pillHighlight:
            guard wordsMatchFirstLine else { return state }
            state.words = usableWords.map { $0.text.trimmingCharacters(in: .whitespaces) }
            state.hasSpaces = first.contains(" ")
            var current = -1
            for (i, w) in usableWords.enumerated() where w.start <= time {
                current = i
            }
            switch template {
            case .karaoke:
                state.mode = .karaoke(highlighted: current + 1)
            case .boxPop:
                var pop = 0
                if current >= 0 {
                    let since = time - usableWords[current].start
                    if since < 0.07 { pop = 2 } else if since < 0.14 { pop = 1 }
                }
                state.mode = .boxPop(current: current, pop: pop)
            default:
                state.mode = .pill(current: current)
            }
            return state
        }
    }

    // MARK: - 単語の時刻の補い

    /// 単語の時刻が今の字幕に合っているか: 単語をつないだ文字が本文と同じ(空白・句読点・記号・大文字小文字は見ない)で、
    /// 単語が字幕の表示の区間と重なっている。文字を直したのに単語が古いまま・字幕だけを動かしたときは false
    private static func wordsFit(_ words: [SubtitleWord], text: String, start: Double, end: Double) -> Bool {
        if end > start {
            let first = words.map { $0.start }.min() ?? start
            let last = words.map { $0.end }.max() ?? end
            if first >= end || last <= start { return false }
        }
        return comparableText(words.map { $0.text }.joined()) == comparableText(text)
    }

    private static let ignoredInComparison = CharacterSet.whitespacesAndNewlines
        .union(.punctuationCharacters)
        .union(.symbols)

    /// 比べるための形(小文字にして、空白・句読点・記号を除く)
    private static func comparableText(_ text: String) -> String {
        var view = String.UnicodeScalarView()
        for scalar in text.lowercased().unicodeScalars where !ignoredInComparison.contains(scalar) {
            view.append(scalar)
        }
        return String(view)
    }

    private final class WordsBox {
        let words: [SubtitleWord]
        init(_ words: [SubtitleWord]) { self.words = words }
    }

    /// 毎フレーム呼ばれるので、作った時刻は文と区間ごとに取っておく
    private static let fallbackWordsCache: NSCache<NSString, WordsBox> = {
        let c = NSCache<NSString, WordsBox>()
        c.countLimit = 300
        return c
    }()

    private static func fallbackWords(text: String, start: Double, end: Double) -> [SubtitleWord] {
        let key = "\(text)|\(start)|\(end)" as NSString
        if let cached = fallbackWordsCache.object(forKey: key) {
            return cached.words
        }
        let words = SubtitleWordTiming.distribute(text: text, start: start, end: end)
        fallbackWordsCache.setObject(WordsBox(words), forKey: key)
        return words
    }

    // MARK: - 内部

    private static func cacheKey(lines: [String], style: SubtitleStyle, renderSize: CGSize, state: DisplayState) -> NSString {
        let text = lines.joined(separator: "\u{1F}")
        let s = "\(text)|\(style.position.rawValue)|\(style.color.rawValue)|\(style.sizeRatio)|"
            + "\(style.hasBackground)|\(style.template.rawValue)|\(style.highlightColorHex)|\(style.fontName ?? "")|"
            + "\(state.key)|\(Int(renderSize.width))x\(Int(renderSize.height))"
        return s as NSString
    }

    private static func subtitleFont(for style: SubtitleStyle, size: CGFloat) -> UIFont {
        if let name = style.fontName, !name.isEmpty, let custom = UIFont(name: name, size: size) {
            return custom
        }
        // 既定は映画字幕のような細めの角ゴシック(太いシステム書体は野暮ったく見えるため)
        if let hiragino = UIFont(name: "HiraginoSans-W3", size: size) {
            return hiragino
        }
        return UIFont.systemFont(ofSize: size, weight: .medium)
    }

    private static func outlineAttributes(font: UIFont, color: UIColor, outlineWidth: CGFloat,
                                          paragraph: NSParagraphStyle?) -> [NSAttributedString.Key: Any] {
        // strokeWidth はフォントサイズに対する %。線は輪郭の中心に描かれるため外側は半分
        let percent = outlineWidth * 2 / max(font.pointSize, 1) * 100
        var attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .strokeColor: color,
            .strokeWidth: NSNumber(value: Double(percent))
        ]
        if let paragraph { attrs[.paragraphStyle] = paragraph }
        return attrs
    }

    private struct WordBox {
        let text: String
        /// ブロック内の位置(左上原点)
        let rect: CGRect
    }

    // MARK: - 表示用テキストの整形

    /// 改行を除いて 1 つの文字列にする(改行位置は breakText で決め直す)
    static func flattened(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains(where: { $0 == "\n" || $0 == "\r" || $0 == "\r\n" }) else { return trimmed }
        let separator = containsJapanese(trimmed) ? "" : " "
        var result = trimmed
            .replacingOccurrences(of: "\r\n", with: separator)
            .replacingOccurrences(of: "\r", with: separator)
            .replacingOccurrences(of: "\n", with: separator)
        while result.contains("  ") {
            result = result.replacingOccurrences(of: "  ", with: " ")
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 字幕の最後の「。」を除く(日本語字幕の慣例。途中の句読点は残す)
    static func strippingFinalPeriod(_ text: String) -> String {
        var result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = result.last, last == "。" || last == "｡" {
            result.removeLast()
            result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return result
    }

    /// ひらがな・カタカナ・漢字・和文記号を含むか
    static func containsJapanese(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            let v = scalar.value
            return (0x3000...0x30FF).contains(v)
                || (0x3400...0x4DBF).contains(v)
                || (0x4E00...0x9FFF).contains(v)
                || (0xFF61...0xFF9F).contains(v)
        }
    }

    // MARK: - 改行(文節・禁則対応)

    /// 行頭に置かない文字(禁則)
    private static let noLineStart: Set<Character> = [
        "、", "。", "，", "．", "・", "：", "；", "？", "！", "ー", "」", "』", "）", "】",
        "ぁ", "ぃ", "ぅ", "ぇ", "ぉ", "っ", "ゃ", "ゅ", "ょ", "ゎ",
        "ァ", "ィ", "ゥ", "ェ", "ォ", "ッ", "ャ", "ュ", "ョ", "ヮ",
        ",", ".", "?", "!", ":", ";", ")", "…", "〜", "～",
    ]
    /// 行末に置かない文字(禁則)
    private static let noLineEnd: Set<Character> = ["「", "『", "（", "【", "(", "“"]
    /// この助詞の直後は改行候補(優先度 2)
    private static let lineBreakParticles: Set<String> = [
        "は", "が", "を", "に", "で", "と", "も", "へ", "や",
        "から", "まで", "より", "けど", "ので", "のに", "って",
    ]

    private struct BrokenText {
        var lines: [String]
        /// 各行の先頭が元の文字列の何文字目か(Character 単位)
        var starts: [Int]
        /// すべての行が幅に収まっているか
        var fits: Bool
    }

    /// 改行候補(位置 p = p 文字目の直前で改行)。優先度順に [、。の後, 助詞の後, 単語境界, 語尾や助詞の直前(ほかに無いときだけ)]
    static func lineBreakCandidates(_ chars: [Character], text: String, japanese: Bool) -> [[Int]] {
        let n = chars.count
        guard n >= 2 else { return [[], [], [], []] }
        var tier1 = Set<Int>()
        var tier2 = Set<Int>()
        var tier3 = Set<Int>()
        let japaneseBreakers: Set<Character> = ["、", "。", "，", "！", "？", "!", "?"]
        let englishBreakers: Set<Character> = [",", ".", ";", ":", "!", "?", "、", "。"]

        for i in 1..<n {
            if japanese, japaneseBreakers.contains(chars[i - 1]) {
                tier1.insert(i)
            }
            if chars[i].isWhitespace {
                if !japanese, englishBreakers.contains(chars[i - 1]) {
                    tier1.insert(i)
                } else {
                    tier3.insert(i)
                }
            }
        }

        // 語尾や助詞の直前(「でき／た」「カフェ／に」)。言葉の途中に見えるので、ほかに分ける所が無いときだけ
        var attached = Set<Int>()
        if japanese {
            let tokenizer = NLTokenizer(unit: .word)
            tokenizer.string = text
            tokenizer.setLanguage(.japanese)
            var previous = ""
            tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
                let lo = text.distance(from: text.startIndex, to: range.lowerBound)
                let hi = text.distance(from: text.startIndex, to: range.upperBound)
                let word = String(text[range])
                if lo > 0, !Self.isBreakMark(chars[lo - 1]), SubtitleSegmenter.attaches(word, to: previous) {
                    attached.insert(lo)
                }
                previous = word
                if Self.lineBreakParticles.contains(word) {
                    tier2.insert(hi)
                }
                tier3.insert(lo)
                tier3.insert(hi)
                return true
            }
            tier2.subtract(attached)
            tier3.subtract(attached)
        }

        func ordered(_ set: Set<Int>) -> [Int] {
            set.filter { $0 > 0 && $0 < n }.sorted()
        }
        return [ordered(tier1), ordered(tier2), ordered(tier3), ordered(attached)]
    }

    /// 空白や句読点(この後ろの助詞は、前の言葉に付いていない)
    private static func isBreakMark(_ c: Character) -> Bool {
        c.isWhitespace || "、。，．,.！？!?…「」『』（）()".contains(c)
    }

    /// p で改行してよいか(禁則: 行頭・行末の文字)
    private static func isLegalBreak(_ chars: [Character], at p: Int) -> Bool {
        var a = p - 1
        while a >= 0, chars[a].isWhitespace { a -= 1 }
        var b = p
        while b < chars.count, chars[b].isWhitespace { b += 1 }
        guard a >= 0, b < chars.count else { return false }
        return !noLineEnd.contains(chars[a]) && !noLineStart.contains(chars[b])
    }

    /// text を最大 maxLines 行に分ける。収まれば 1 行のまま。
    /// allowedStarts を渡すと、2 行目以降の先頭がその文字位置(単語の先頭)になる位置だけで改行する
    private static func breakText(_ text: String, font: UIFont, maxWidth: CGFloat, maxLines: Int,
                                  allowedStarts: Set<Int>?) -> BrokenText {
        let chars = Array(text)
        let count = chars.count
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        var widthCache: [Int: CGFloat] = [:]

        func trim(_ lo: Int, _ hi: Int) -> (Int, Int) {
            var a = lo
            var b = hi
            while a < b, chars[a].isWhitespace { a += 1 }
            while b > a, chars[b - 1].isWhitespace { b -= 1 }
            return (a, b)
        }
        func width(_ lo: Int, _ hi: Int) -> CGFloat {
            let (a, b) = trim(lo, hi)
            guard a < b else { return 0 }
            let key = a * (count + 1) + b
            if let cached = widthCache[key] { return cached }
            let w = ceil((String(chars[a..<b]) as NSString).size(withAttributes: attrs).width)
            widthCache[key] = w
            return w
        }
        func make(_ breaks: [Int]) -> BrokenText {
            var lines: [String] = []
            var starts: [Int] = []
            var fits = true
            let bounds = [0] + breaks + [count]
            for k in 0..<(bounds.count - 1) {
                let (a, b) = trim(bounds[k], bounds[k + 1])
                guard a < b else { continue }
                lines.append(String(chars[a..<b]))
                starts.append(a)
                if width(a, b) > maxWidth { fits = false }
            }
            return BrokenText(lines: lines, starts: starts, fits: fits)
        }

        let (a0, b0) = trim(0, count)
        guard a0 < b0 else { return BrokenText(lines: [], starts: [], fits: true) }
        if maxLines <= 1 || width(a0, b0) <= maxWidth { return make([]) }

        // --- 候補(禁則を満たすもの)
        let japanese = containsJapanese(text)
        let rawTiers = lineBreakCandidates(chars, text: text, japanese: japanese)
        var tiers: [[Int]] = rawTiers.map { tier in tier.filter { isLegalBreak(chars, at: $0) } }
        if let allowedStarts {
            // 単語ボックスの途中で行が変わらないよう、単語の先頭で始まる位置だけに絞る
            let restricted = tiers.map { tier in tier.filter { allowedStarts.contains(trim($0, count).0) } }
            if restricted.contains(where: { !$0.isEmpty }) {
                tiers = restricted
            } else {
                let wordStarts = allowedStarts.filter { $0 > a0 && $0 < b0 && isLegalBreak(chars, at: $0) }.sorted()
                if !wordStarts.isEmpty { tiers = [wordStarts] }
            }
        }

        // --- バランスの良い位置を再帰的に選ぶ(1 行目がやや短いか同じ長さを優先)
        let bias = font.pointSize * 0.5
        func split(_ lo: Int, _ hi: Int, _ k: Int) -> [Int] {
            let (a, b) = trim(lo, hi)
            guard k >= 2, a < b else { return [] }
            let total = width(a, b)
            if total <= maxWidth { return [] }
            let target = total / CGFloat(k)
            func cost(_ p: Int) -> CGFloat {
                let w1 = width(a, p)
                return abs(w1 - target) + (w1 > target ? bias : 0)
            }
            func valid(_ p: Int) -> Bool {
                p > a && p < b && width(a, p) > 0 && width(p, b) > 0
            }
            func fitsWidth(_ p: Int) -> Bool {
                width(a, p) <= maxWidth && width(p, b) <= maxWidth * CGFloat(k - 1)
            }
            func inBand(_ p: Int) -> Bool {
                let w1 = width(a, p)
                let w2 = width(p, b)
                let fraction = w1 / max(1, w1 + w2)
                return abs(fraction - 1 / CGFloat(k)) <= 0.15
            }
            /// 少し片寄っていても、言葉の切れ目で分ける(「でき／た」にするよりよい)
            func isNear(_ p: Int) -> Bool {
                let w1 = width(a, p)
                return abs(w1 / max(1, w1 + width(p, b)) - 1 / CGFloat(k)) <= 0.3
            }
            func best(_ positions: [Int]) -> Int? {
                positions.min { cost($0) < cost($1) }
            }
            var choice: Int? = nil
            // 4 番目(語尾や助詞の直前)は、言葉の切れ目で分けられないときだけ
            for tier in tiers.prefix(3) {
                if let p = best(tier.filter { valid($0) && fitsWidth($0) && inBand($0) }) {
                    choice = p
                    break
                }
            }
            if choice == nil {
                choice = best(tiers.prefix(3).flatMap { $0 }.filter { valid($0) && fitsWidth($0) && isNear($0) })
                    ?? best(tiers.dropFirst(3).flatMap { $0 }.filter { valid($0) && fitsWidth($0) && inBand($0) })
            }
            if choice == nil {
                let all = tiers.flatMap { $0 }
                choice = best(all.filter { valid($0) && fitsWidth($0) }) ?? best(all.filter { valid($0) })
            }
            guard let p = choice else { return [] }
            return [p] + split(p, b, k - 1)
        }

        let balanced = make(split(0, count, maxLines))
        if balanced.fits || maxLines < 3 { return balanced }

        // --- 3 行でも収まらない: 収まる最も遠い候補で順に折り返す(単語が長すぎるときだけ文字単位)
        let candidateSet = Set(tiers.flatMap { $0 })
        var breaks: [Int] = []
        var lo = a0
        while width(lo, b0) > maxWidth, breaks.count < 12 {
            var chosen: Int? = nil
            for p in stride(from: b0 - 1, to: lo, by: -1)
                where candidateSet.contains(p) && width(lo, p) > 0 && width(lo, p) <= maxWidth {
                chosen = p
                break
            }
            if chosen == nil {
                for p in stride(from: b0 - 1, to: lo, by: -1)
                    where width(lo, p) > 0 && width(lo, p) <= maxWidth && isLegalBreak(chars, at: p) {
                    chosen = p
                    break
                }
            }
            if chosen == nil, lo + 1 < b0 { chosen = lo + 1 }
            guard let p = chosen else { break }
            breaks.append(p)
            lo = p
        }
        return make(breaks)
    }

    /// 言葉の切れ目で maxLines 行に分けた行。maxLines が 3 で収まらないときは、もっと多くの行になる
    static func brokenLines(_ text: String, font: UIFont, maxWidth: CGFloat, maxLines: Int = 2) -> [String] {
        breakText(text, font: font, maxWidth: maxWidth, maxLines: maxLines, allowedStarts: nil).lines
    }

    /// 各単語が text の何文字目から始まるか(見つからなければ直前の続き)
    private static func wordOffsets(_ words: [String], in text: String) -> [Int] {
        var result: [Int] = []
        var cursor = text.startIndex
        var fallback = 0
        for word in words {
            if !word.isEmpty, let range = text.range(of: word, range: cursor..<text.endIndex) {
                result.append(text.distance(from: text.startIndex, to: range.lowerBound))
                cursor = range.upperBound
                fallback = text.distance(from: text.startIndex, to: range.upperBound)
            } else {
                result.append(fallback)
                fallback += word.count
            }
        }
        return result
    }

    // MARK: - 改行とフォントサイズの決定

    private struct LayoutPlan {
        var fontSize: CGFloat
        var font: UIFont
        /// 単語ブロック以外の行のフォント
        var restFont: UIFont
        var blocks: [BrokenText]
    }

    /// 各ブロック(原文 / 訳文)を最大 2 行に。収まらなければ 80% まで縮小し、最後は 3 行目を使う
    private static func makePlan(lines: [String], baseFontSize: CGFloat, style: SubtitleStyle, useWords: Bool,
                                 allowedStarts: Set<Int>?, maxBoxWidth: CGFloat) -> LayoutPlan {
        func attempt(_ scale: CGFloat, maxLines: Int) -> LayoutPlan {
            let size = max(8, (baseFontSize * scale).rounded())
            let font = subtitleFont(for: style, size: size)
            let restFont = useWords ? subtitleFont(for: style, size: (size * 0.85).rounded()) : font
            let paddingX = (size * 0.5).rounded()
            let maxTextWidth = max(size, maxBoxWidth - paddingX * 2)
            var blocks: [BrokenText] = []
            for (index, line) in lines.enumerated() {
                let isWordBlock = useWords && index == 0
                blocks.append(breakText(line, font: isWordBlock ? font : restFont, maxWidth: maxTextWidth,
                                        maxLines: maxLines, allowedStarts: isWordBlock ? allowedStarts : nil))
            }
            return LayoutPlan(fontSize: size, font: font, restFont: restFont, blocks: blocks)
        }
        let scales: [CGFloat] = [1.0, 0.95, 0.9, 0.85, 0.8]
        for scale in scales {
            let plan = attempt(scale, maxLines: 2)
            if plan.blocks.allSatisfy({ $0.fits }) { return plan }
        }
        return attempt(0.8, maxLines: 3)
    }

    /// 単語を、決められた行(lineOfWord)に並べて各行を中央揃えにする
    private static func layoutWords(_ words: [String], lineOfWord: [Int], font: UIFont, hasSpaces: Bool)
        -> (boxes: [WordBox], size: CGSize) {
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        let spaceWidth: CGFloat = hasSpaces
            ? ceil((" " as NSString).size(withAttributes: attrs).width)
            : (font.pointSize * 0.1).rounded()
        let lineHeight = ceil(font.lineHeight * 1.3)
        let lineCount = max(1, (lineOfWord.max() ?? 0) + 1)
        var lines: [[(text: String, width: CGFloat)]] = Array(repeating: [], count: lineCount)
        var lineWidths: [CGFloat] = Array(repeating: 0, count: lineCount)
        for (index, word) in words.enumerated() {
            let line = index < lineOfWord.count ? min(max(0, lineOfWord[index]), lineCount - 1) : lineCount - 1
            let width = ceil((word as NSString).size(withAttributes: attrs).width)
            lineWidths[line] = lines[line].isEmpty ? width : lineWidths[line] + spaceWidth + width
            lines[line].append((text: word, width: width))
        }
        let blockWidth = lineWidths.max() ?? 0
        var boxes: [WordBox] = []
        var row = 0
        for (lineIndex, line) in lines.enumerated() where !line.isEmpty {
            var x = ((blockWidth - lineWidths[lineIndex]) / 2).rounded()
            let y = CGFloat(row) * lineHeight
            for item in line {
                boxes.append(WordBox(text: item.text, rect: CGRect(x: x, y: y, width: item.width, height: lineHeight)))
                x += item.width + spaceWidth
            }
            row += 1
        }
        return (boxes, CGSize(width: ceil(blockWidth), height: lineHeight * CGFloat(max(row, 1))))
    }

    /// 通常描画する 1 行
    private struct TextLine {
        let text: String
        /// タイプライターで表示する文字数(nil = 全部)
        let visible: Int?
        /// そのうち、もう出そろった文字の数(残りの visible までが、いま出たばかりの文字)
        let settled: Int?
        let width: CGFloat
    }

    /// 1 行の中の、まとめて描く部分(出そろった文字と、いま出たばかりの文字)
    private struct LinePiece {
        let text: String
        /// 行の左端からの位置
        let dx: CGFloat
        let width: CGFloat
        let scale: CGFloat
    }

    private static func pieces(of line: TextLine, attributes: [NSAttributedString.Key: Any], freshScale: CGFloat) -> [LinePiece] {
        guard let visible = line.visible else {
            return line.text.isEmpty ? [] : [LinePiece(text: line.text, dx: 0, width: line.width, scale: 1)]
        }
        let shown = String(line.text.prefix(visible))
        guard !shown.isEmpty else { return [] }
        let settled = min(shown.count, line.settled ?? shown.count)
        guard settled < shown.count else { return [LinePiece(text: shown, dx: 0, width: line.width, scale: 1)] }
        let fresh = String(shown.dropFirst(settled))
        let width = (fresh as NSString).size(withAttributes: attributes).width
        let end = (shown as NSString).size(withAttributes: attributes).width
        var result: [LinePiece] = []
        if settled > 0 {
            result.append(LinePiece(text: String(shown.prefix(settled)), dx: 0, width: end - width, scale: 1))
        }
        result.append(LinePiece(text: fresh, dx: max(0, end - width), width: width, scale: freshScale))
        return result
    }

    private static func render(lines: [String], state: DisplayState, style: SubtitleStyle, renderSize: CGSize) -> CIImage? {
        let canvasW = renderSize.width
        let canvasH = renderSize.height
        let template = style.template
        let ratio = min(max(style.sizeRatio, 0.01), 0.3)
        // 画面の短い辺を基準にする(横長の 4K で字幕が大きくなりすぎないように)
        let baseSide: CGFloat = min(canvasW, canvasH)
        var baseFontSize = max(8, (ratio * baseSide).rounded())
        let isBold = template == .outlineBig || template == .glow
        if isBold { baseFontSize = (baseFontSize * 1.25).rounded() }

        if let visible = state.visibleCharacters, visible <= 0 { return nil }

        // --- 改行とフォントサイズ(全テンプレート共通)
        let useWords = !state.words.isEmpty
        let wordStarts: [Int] = useWords ? wordOffsets(state.words, in: lines[0]) : []
        let allowedStarts: Set<Int>? = useWords ? Set(wordStarts.filter { $0 > 0 }) : nil
        // 縦の画面は右のボタン列にかからないよう、横幅を少し狭める
        let isPortrait = canvasH > canvasW * 1.2
        let plan = makePlan(lines: lines, baseFontSize: baseFontSize, style: style, useWords: useWords,
                            allowedStarts: allowedStarts, maxBoxWidth: canvasW * (isPortrait ? 0.8 : 0.9))
        let fontSize = plan.fontSize
        let font = plan.font
        let restFont = plan.restFont

        let paddingX = (fontSize * 0.5).rounded()
        let paddingY = (fontSize * 0.3).rounded()
        let lineSpacing = fontSize * 0.12

        let textColor = style.color.uiColor
        let isDarkText = style.color == .black
        let outlineColor: UIColor = isDarkText ? .white : .black
        let highlight = UIColor(hex: style.highlightColorHex) ?? UIColor(red: 1, green: 0.84, blue: 0.29, alpha: 1)

        // 縁取りの太さ(背景ありなら無し。outlineBig と glow は常に太く)
        // 縁取りは髪の毛ほどの細さにして、代わりに柔らかい影で読みやすくする
        var outlineWidth: CGFloat = style.hasBackground ? 0 : max(1, (fontSize * 0.03).rounded())
        if isBold { outlineWidth = max(3, (fontSize * 0.14).rounded()) }

        // --- 計測: 単語ブロック(1 行目の字幕。行の割り当ては改行結果と同じ = 文字位置で判定)
        var wordBlock: (boxes: [WordBox], size: CGSize) = ([], .zero)
        if useWords {
            let starts = plan.blocks.first?.starts ?? [0]
            let lineOfWord: [Int] = wordStarts.map { offset in
                var line = 0
                for (index, start) in starts.enumerated() where start <= offset {
                    line = index
                }
                return line
            }
            wordBlock = layoutWords(state.words, lineOfWord: lineOfWord, font: font, hasSpaces: state.hasSpaces)
        }

        // --- 計測: 通常描画の行
        let restAttributes: [NSAttributedString.Key: Any] = [.font: restFont, .foregroundColor: textColor]
        var textLines: [TextLine] = []
        for (blockIndex, block) in plan.blocks.enumerated() {
            if useWords && blockIndex == 0 { continue }
            for (lineIndex, text) in block.lines.enumerated() {
                var visible: Int? = nil
                var settled: Int? = nil
                if blockIndex == 0, let total = state.visibleCharacters {
                    let start = lineIndex < block.starts.count ? block.starts[lineIndex] : 0
                    visible = min(text.count, max(0, total - start))
                    settled = min(text.count, max(0, total - state.freshCharacters - start))
                }
                let width = ceil((text as NSString).size(withAttributes: restAttributes).width)
                textLines.append(TextLine(text: text, visible: visible, settled: settled, width: width))
            }
        }
        let restLineHeight = ceil(restFont.lineHeight)
        let restHeight: CGFloat = textLines.isEmpty
            ? 0
            : ceil(restLineHeight * CGFloat(textLines.count) + lineSpacing * CGFloat(textLines.count - 1))
        let restWidth = textLines.map { $0.width }.max() ?? 0

        let gap: CGFloat = (useWords && !textLines.isEmpty) ? (fontSize * 0.25).rounded() : 0
        let textWidth = ceil(max(wordBlock.size.width, restWidth))
        let textHeight = wordBlock.size.height + gap + restHeight
        guard textWidth > 0, textHeight > 0 else { return nil }

        // 箱・帯が単語からはみ出す分
        let boxPadX = (fontSize * 0.22).rounded()
        let boxPadY = (fontSize * 0.12).rounded()
        // ぷっくりは、光がかたまりの端で切れないように少し広く取る
        let glowRoom: CGFloat = template == .glow ? (fontSize * 0.12).rounded() : 0
        let extra: CGFloat = useWords ? max(outlineWidth, boxPadX + 2, boxPadY + 2) : outlineWidth + glowRoom

        let imageWidth = ceil(textWidth + paddingX * 2 + extra * 2)
        let imageHeight = ceil(textHeight + paddingY * 2 + extra * 2)
        let imageSize = CGSize(width: imageWidth, height: imageHeight)
        let textRect = CGRect(x: paddingX + extra, y: paddingY + extra, width: textWidth, height: textHeight)

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: imageSize, format: format)

        let uiImage = renderer.image { context in
            let cg = context.cgContext
            // 縁取りの角を丸くする(既定のとがった角だと、文字の端で縁がギザギザに飛び出して見える)
            cg.setLineJoin(.round)
            cg.setLineCap(.round)
            if !style.hasBackground && !isBold {
                let shadowColor: UIColor = isDarkText ? UIColor.white.withAlphaComponent(0.6) : UIColor.black.withAlphaComponent(0.75)
                let shadowOffset = CGSize(width: 0, height: fontSize * 0.04)
                let shadowBlur: CGFloat = fontSize * 0.18
                cg.setShadow(offset: shadowOffset, blur: shadowBlur, color: shadowColor.cgColor)
            }
            if style.hasBackground {
                let bgColor: UIColor = isDarkText
                    ? UIColor(white: 1.0, alpha: 0.7)
                    : UIColor(white: 0.0, alpha: 0.55)
                let path = UIBezierPath(roundedRect: CGRect(origin: .zero, size: imageSize),
                                        cornerRadius: fontSize * 0.3)
                bgColor.setFill()
                path.fill()
            }

            // --- 単語ブロック(1 行目の字幕)
            if useWords {
                let blockOriginX = textRect.minX + ((textWidth - wordBlock.size.width) / 2).rounded()
                let blockOriginY = textRect.minY
                let glyphHeight = font.lineHeight
                for (index, box) in wordBlock.boxes.enumerated() {
                    let rect = box.rect.offsetBy(dx: blockOriginX, dy: blockOriginY)
                    let origin = CGPoint(x: rect.minX, y: rect.minY + ((rect.height - glyphHeight) / 2).rounded())
                    var fillColor = textColor
                    var drawOutline = outlineWidth > 0

                    switch state.mode {
                    case .none:
                        break
                    case .karaoke(let highlighted):
                        if index < highlighted { fillColor = highlight }
                    case .boxPop(let current, let pop):
                        if index == current {
                            let scale: CGFloat = pop == 2 ? 1.12 : (pop == 1 ? 1.05 : 1.0)
                            let glyphRect = CGRect(x: rect.minX, y: origin.y, width: rect.width, height: glyphHeight)
                            var boxRect = glyphRect.insetBy(dx: -boxPadX, dy: -boxPadY)
                            if scale != 1 {
                                let cx = boxRect.midX
                                let cy = boxRect.midY
                                boxRect = CGRect(x: cx - boxRect.width * scale / 2, y: cy - boxRect.height * scale / 2,
                                                 width: boxRect.width * scale, height: boxRect.height * scale)
                            }
                            let path = UIBezierPath(roundedRect: boxRect, cornerRadius: fontSize * 0.18)
                            highlight.setFill()
                            path.fill()
                            fillColor = UIColor(white: 0.08, alpha: 1)
                            drawOutline = false
                            if scale != 1 {
                                cg.saveGState()
                                cg.translateBy(x: glyphRect.midX, y: glyphRect.midY)
                                cg.scaleBy(x: scale, y: scale)
                                cg.translateBy(x: -glyphRect.midX, y: -glyphRect.midY)
                                NSAttributedString(string: box.text, attributes: [.font: font, .foregroundColor: fillColor])
                                    .draw(at: origin)
                                cg.restoreGState()
                                continue
                            }
                        }
                    case .pill(let current):
                        if index == current {
                            let glyphRect = CGRect(x: rect.minX, y: origin.y, width: rect.width, height: glyphHeight)
                            let pillRect = glyphRect.insetBy(dx: -boxPadX, dy: -boxPadY * 0.6)
                            let path = UIBezierPath(roundedRect: pillRect, cornerRadius: pillRect.height / 2)
                            highlight.withAlphaComponent(0.95).setFill()
                            path.fill()
                            fillColor = .white
                            drawOutline = false
                        }
                    }

                    if drawOutline {
                        let strokeAttrs = outlineAttributes(font: font, color: outlineColor,
                                                            outlineWidth: outlineWidth, paragraph: nil)
                        NSAttributedString(string: box.text, attributes: strokeAttrs).draw(at: origin)
                    }
                    NSAttributedString(string: box.text, attributes: [.font: font, .foregroundColor: fillColor])
                        .draw(at: origin)
                }
            }

            // --- 通常描画の行(1 行ずつ中央揃え。タイプライターは完成形の位置に左から表示)
            if !textLines.isEmpty {
                let strokeAttrs = outlineAttributes(font: restFont, color: template == .glow ? highlight : outlineColor,
                                                    outlineWidth: outlineWidth, paragraph: nil)
                let freshScale = DisplayState.freshScales[min(state.freshStage, DisplayState.freshScales.count - 1)]
                func drawLines(edge: Bool, fill: Bool) {
                    var y = textRect.minY + wordBlock.size.height + gap
                    for line in textLines {
                        let x = textRect.minX + ((textWidth - line.width) / 2).rounded()
                        for piece in pieces(of: line, attributes: restAttributes, freshScale: freshScale) {
                            let origin = CGPoint(x: x + piece.dx, y: y.rounded())
                            if piece.scale != 1 {
                                // 出たばかりの文字は、その文字のまん中から大きさを変える
                                let center = CGPoint(x: origin.x + piece.width / 2, y: origin.y + restLineHeight / 2)
                                cg.saveGState()
                                cg.translateBy(x: center.x, y: center.y)
                                cg.scaleBy(x: piece.scale, y: piece.scale)
                                cg.translateBy(x: -center.x, y: -center.y)
                            }
                            if edge, outlineWidth > 0 {
                                NSAttributedString(string: piece.text, attributes: strokeAttrs).draw(at: origin)
                            }
                            if fill {
                                NSAttributedString(string: piece.text, attributes: restAttributes).draw(at: origin)
                            }
                            if piece.scale != 1 { cg.restoreGState() }
                        }
                        y += restLineHeight + lineSpacing
                    }
                }
                if template == .glow {
                    // ぷっくり: 縁と光を全部の行に描いてから、文字を重ねる(下の行の光が、上の行の文字にかからないように)
                    let rounds: [(blur: CGFloat, alpha: CGFloat)] = [(fontSize * 0.34, 0.85), (fontSize * 0.16, 0.9)]
                    for (blur, alpha) in rounds {
                        cg.setShadow(offset: .zero, blur: blur, color: highlight.withAlphaComponent(alpha).cgColor)
                        drawLines(edge: true, fill: false)
                    }
                    cg.setShadow(offset: .zero, blur: 0, color: nil)
                    drawLines(edge: false, fill: true)
                } else {
                    drawLines(edge: true, fill: true)
                }
            }
        }

        guard let cgImage = uiImage.cgImage else { return nil }
        let ciImage = CIImage(cgImage: cgImage)

        // 配置(CoreImage 座標: 原点は左下)。
        // 縦の画面では、下は説明文(下から約 20%)の上、上はタブ(上から約 8%)の下に置く
        let bottomMargin = (canvasH * (isPortrait ? 0.24 : 0.07)).rounded()
        let topMargin = (canvasH * (isPortrait ? 0.11 : 0.07)).rounded()
        let x = ((canvasW - imageWidth) / 2).rounded()
        let y: CGFloat
        switch style.position {
        case .top:
            y = canvasH - topMargin - imageHeight
        case .center:
            y = ((canvasH - imageHeight) / 2).rounded()
        case .bottom:
            y = bottomMargin
        }
        return ciImage.transformed(by: CGAffineTransform(translationX: x, y: y))
    }
}
