import Foundation

// =====================================================================
// 字幕・テロップが出る瞬間の音(泡の音)。
// 音の時刻は、字幕・テロップの時刻から毎回求める。動かす・切る・並べ替えると、音も一緒に動く
// (タイムラインに効果音の部品は増やさない。CompositionBuilder がこの clips(...) を音として入れる)。
//   1 回だけの音   : 出た瞬間に 1 回
//   letters       : 1 文字ずつ出しながら、文字に合わせて 0.1 秒おきに鳴らす
// 音は tools/sfx/make_bubbles.py で計算して作ったもの(録音した音は使っていない)。
// =====================================================================

struct CaptionSound: Equatable, Hashable {
    enum Kind: String, CaseIterable, Identifiable {
        case puku, poko, petit, powan, letters

        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .puku: return String(localized: "ぷくっ")
            case .poko: return String(localized: "ぽこっ")
            case .petit: return String(localized: "ぷちっ")
            case .powan: return String(localized: "ぽわん")
            case .letters: return String(localized: "1文字ずつぽこぽこ")
            }
        }

        /// 鳴らす同梱の効果音(SFXCatalog の id)
        var soundID: String { "bubble_\(rawValue)" }

        var url: URL? { SFXLibrary.url(forFileName: SFXLibrary.fileName(for: soundID)) }
    }

    static let defaultVolume: Float = 0.6

    var kind: Kind = .puku
    /// 0...1
    var volume: Float = CaptionSound.defaultVolume

    init(kind: Kind = .puku, volume: Float = CaptionSound.defaultVolume) {
        self.kind = kind
        self.volume = volume.isFinite ? min(max(volume, 0), 1) : CaptionSound.defaultVolume
    }

    /// 保存データから。知らない種類(新しい版で増えた音)は「なし」として読む
    init?(storedKind: String?, volume: Float?) {
        guard let kind = storedKind.flatMap({ Kind(rawValue: $0) }) else { return nil }
        self.init(kind: kind, volume: volume ?? CaptionSound.defaultVolume)
    }

    // MARK: - 1 文字ずつ

    /// 文字に合わせる音の間隔(秒)。bubble_letters.m4a の中の間隔(make_bubbles.py の LETTER_STEP)と同じにする
    static let letterStep = 0.1
    /// bubble_letters.m4a に入っている音の数
    static let letterSoundCount = 40

    /// 音を付けて出す文字の数(空白と改行は数えない)
    static func letterCount(_ text: String) -> Int {
        text.reduce(0) { $1.isWhitespace ? $0 : $0 + 1 }
    }

    /// 空白を除いて letters 文字が見えるところまでの長さ(空白も入れた文字数)
    static func prefixLength(of text: String, letters: Int) -> Int {
        guard letters > 0 else { return 0 }
        var seen = 0
        for (index, character) in text.enumerated() where !character.isWhitespace {
            seen += 1
            if seen == letters { return index + 1 }
        }
        return text.count
    }

    /// 1 回に出す文字の数。字幕の長さの 6 割までに出し終える(読む時間を残す)
    private static func lettersPerStep(count: Int, duration: Double) -> Int {
        let room = duration.isFinite ? max(0, duration) * 0.6 : 0
        let most = min(letterSoundCount, max(1, Int((room / letterStep + 0.0001).rounded(.down))))
        return max(1, (count + most - 1) / most)
    }

    /// 何回に分けて出すか(= 鳴らす音の数)
    static func letterSteps(count: Int, duration: Double) -> Int {
        guard count > 0 else { return 0 }
        let perStep = lettersPerStep(count: count, duration: duration)
        return (count + perStep - 1) / perStep
    }

    /// 出てから elapsed 秒のときの見え方。
    /// visible = 見えている文字の数、fresh = そのうち、いま出たばかりの文字の数、age = その文字が出てからの秒
    static func visibleLetters(count: Int, elapsed: Double, duration: Double) -> (visible: Int, fresh: Int, age: Double) {
        guard count > 0, elapsed.isFinite, elapsed >= 0 else { return (0, 0, 0) }
        let perStep = lettersPerStep(count: count, duration: duration)
        let steps = (count + perStep - 1) / perStep
        let index = Int((min(elapsed, 1000) / letterStep + 0.0001).rounded(.down))
        guard index < steps else { return (count, 0, 0) }
        let visible = min(count, (index + 1) * perStep)
        return (visible, visible - index * perStep, max(0, elapsed - Double(index) * letterStep))
    }

    // MARK: - 鳴らす場所

    /// 近すぎる音(同時に出る字幕とテロップなど)は 1 つにまとめる間隔(秒)
    static let shortestGap = 0.05

    /// 字幕とテロップの時刻から、鳴らす音を並べる(ナレーションと同じ形。start の順)。
    /// urlFor は音のファイルの場所(テストで差し替える)
    static func clips(subtitles: [SubtitleCue], style: SubtitleStyle, texts: [TextClip], total: Double,
                      urlFor: (Kind) -> URL? = { $0.url }) -> [NarrationClip] {
        guard total > 0 else { return [] }
        var wanted: [(start: Double, sound: CaptionSound, letters: Int, duration: Double)] = []
        for cue in subtitles where cue.end > cue.start && cue.start >= 0 && cue.start < total {
            let own = cue.resolvedStyle(style)
            guard let sound = own.effectiveSound, sound.volume > 0.001 else { continue }
            // 実際に出る 1 行目(SubtitleRenderer と同じ整え方)。出る文字がない字幕では鳴らさない
            let firstLine: String = cue.displayLines(mode: own.displayMode)
                .map { SubtitleRenderer.strippingFinalPeriod(SubtitleRenderer.flattened($0)) }
                .first { !$0.isEmpty } ?? ""
            let count = letterCount(firstLine)
            guard count > 0 else { continue }
            wanted.append((cue.start, sound, count, cue.duration))
        }
        for text in texts where text.duration > 0 && text.start >= 0 && text.start < total && text.mosaic == nil {
            guard let sound = text.sound, sound.volume > 0.001 else { continue }
            // 動くステッカーは文字を 1 つずつ出さないので、1 回だけ
            let count = text.vectorSticker != nil ? 1 : letterCount(TextRenderer.visibleText(of: text))
            guard count > 0 else { continue }
            wanted.append((text.start, sound, count, text.duration))
        }
        wanted.sort { $0.start < $1.start }

        var result: [NarrationClip] = []
        for item in wanted {
            if let last = result.last, item.start - last.start < shortestGap { continue }
            guard let url = urlFor(item.sound.kind) else { continue }
            var length = 1.0
            if item.sound.kind == .letters {
                length = Double(letterSteps(count: item.letters, duration: item.duration)) * letterStep
            }
            length = min(length, total - item.start)
            guard length > 0.02 else { continue }
            result.append(NarrationClip(url: url, name: item.sound.kind.displayName, start: item.start,
                                        duration: length, volume: item.sound.volume))
        }
        return result
    }
}

// MARK: - デザインごとの性質

extension CaptionTemplate {
    /// 単語ごとに色や箱を付ける描き方か(1 文字ずつ出すことはできない)
    var drawsWordByWord: Bool {
        switch self {
        case .karaoke, .boxPop, .pillHighlight: return true
        case .plain, .glow, .outlineBig, .typewriter: return false
        }
    }

    /// 強調色を使う描き方か(ぷっくりでは縁と光の色)
    var usesHighlightColor: Bool { drawsWordByWord || self == .glow }

    /// 単語の時刻を使う描き方か
    var needsWordTimes: Bool {
        switch self {
        case .plain, .glow, .outlineBig: return false
        case .karaoke, .boxPop, .pillHighlight, .typewriter: return true
        }
    }
}

extension SubtitleStyle {
    /// 実際に鳴らす音。単語ごとの描き方では 1 文字ずつ出せないので、小さな泡 1 回にする
    var effectiveSound: CaptionSound? {
        guard var value = sound else { return nil }
        if value.kind == .letters, template.drawsWordByWord { value.kind = .petit }
        return value
    }

    /// 1 文字ずつ出すか(音と同じ間隔で)
    var revealsLetters: Bool { effectiveSound?.kind == .letters }
}

// MARK: - ぷっくり(丸くて太い文字 + 色つきの縁 + 同じ色のやわらかい光)

enum PuffyCaption {
    /// 自作のフォント「ぷにまるポップ」(Resources/Fonts。BundledFonts に登録)
    static let fontName = "VMPunimaru-Regular"

    struct Tone: Identifiable {
        let hex: String
        let nameKey: String
        var id: String { hex }
        var name: String { String(localized: String.LocalizationValue(nameKey)) }
    }

    /// 縁と光の色(先頭が最初の色)
    static let tones: [Tone] = [
        Tone(hex: "#FF7DB8", nameKey: "ピンク"),
        Tone(hex: "#FF8E72", nameKey: "コーラル"),
        Tone(hex: "#FFC22E", nameKey: "黄"),
        Tone(hex: "#45CBA0", nameKey: "ミント"),
        Tone(hex: "#4FB6F2", nameKey: "水色"),
        Tone(hex: "#A587F8", nameKey: "ラベンダー"),
    ]

    /// 「ぷっくり」を選ぶ前の文字と色(ほかのデザインへ移るときに戻す)
    struct Before: Equatable {
        var fontName: String?
        var highlightColorHex: String
    }

    /// 自分で選んだフォントは残し、標準の角ゴシックのときだけ丸い文字に替える
    static func replaces(_ name: String?) -> Bool {
        name == nil || name?.isEmpty == true || name?.hasPrefix("HiraginoSans") == true
    }

    /// 「ぷっくり」の見本に使う色(今の強調色が最初の黄色のままなら、選んだときに入る色)
    static func toneHex(for style: SubtitleStyle) -> String {
        guard style.template != .glow, style.highlightColorHex.uppercased() == SubtitleStyle().highlightColorHex else {
            return style.highlightColorHex
        }
        return tones[0].hex
    }

    /// 出た瞬間に「ぷくっ」とふくらむ動き(出てからの秒 → 大きさの倍率)
    static let popLength = 0.16
    static func popScale(elapsed: Double) -> Double {
        let points: [(at: Double, scale: Double)] = [(0, 0.75), (0.05, 1.08), (0.10, 0.97), (popLength, 1)]
        guard elapsed.isFinite, elapsed < popLength else { return 1 }
        guard elapsed > 0 else { return points[0].scale }
        for (a, b) in zip(points, points.dropFirst()) where elapsed <= b.at {
            return a.scale + (b.scale - a.scale) * (elapsed - a.at) / (b.at - a.at)
        }
        return 1
    }
}

extension SubtitleStyle {
    /// デザインを選ぶ。「ぷっくり」では、見本と同じ見た目になるように丸い文字と最初の色も一緒に入れる
    /// (自分で選んだフォントと色はそのまま)。ほかのデザインへ移ると、一緒に入れた分だけ選ぶ前に戻す
    mutating func choose(_ next: CaptionTemplate, before: inout PuffyCaption.Before?) {
        guard next != template else { return }
        let firstTone = PuffyCaption.tones[0].hex
        if next == .glow {
            before = PuffyCaption.Before(fontName: fontName, highlightColorHex: highlightColorHex)
            if PuffyCaption.replaces(fontName) { fontName = PuffyCaption.fontName }
            if highlightColorHex.uppercased() == SubtitleStyle().highlightColorHex { highlightColorHex = firstTone }
        } else if template == .glow, let old = before {
            if fontName == PuffyCaption.fontName { fontName = old.fontName }
            if highlightColorHex.uppercased() == firstTone { highlightColorHex = old.highlightColorHex }
            before = nil
        }
        template = next
    }
}
