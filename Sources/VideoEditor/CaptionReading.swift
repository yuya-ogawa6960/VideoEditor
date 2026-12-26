import Foundation

// =====================================================================
// 言葉の読み。端末に入っている日本語の辞書で調べる(通信しない)。
//   - AI の直しが、同じ読みの漢字の直しか(「合う」→「会う」)、別の言葉かを見分ける(SubtitlePolisher.isPlausible)
//   - かなで書かれた名前を、利用者が登録した書き方にする(CaptionTermDictionary)
// =====================================================================

enum CaptionReading {
    /// 読みが同じか(どちらかの読みが分からなければ false)
    static func isSame(_ a: String, _ b: String) -> Bool {
        guard let first = key(a), let second = key(b) else { return false }
        return first == second
    }

    /// 比べるための読み。ひらがなにして記号を除き、伸ばす音の書き方をそろえる(「おう」「おお」「オー」→「おー」)
    static func key(_ text: String) -> String? {
        let letters = text.filter { !$0.isWhitespace && !$0.isPunctuation && !$0.isSymbol }
        guard !letters.isEmpty else { return nil }
        let kana = isKana(letters) ? letters : (hiragana(letters) ?? "")
        let result = folded(kana)
        return result.isEmpty || !isKana(result) ? nil : result
    }

    /// ひらがな・カタカナ・長音だけか
    static func isKana(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy { (0x3041...0x3096).contains($0.value) || (0x30A1...0x30FC).contains($0.value) }
    }

    /// カタカナの字があるか(長音だけなら false)
    static func hasKatakana(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x30A1...0x30FA).contains($0.value) }
    }

    /// 拍の数(「きゃ」は 1 つ、「っ」「ー」も 1 つ)
    static func moraCount(_ kana: String) -> Int {
        kana.filter { !"ゃゅょぁぃぅぇぉゎ".contains(CaptionFixGuard.hiragana($0)) }.count
    }

    private static let vowelRows: [(kana: String, vowel: Character)] = [
        ("あかさたなはまやらわがざだばぱぁゃゎ", "あ"), ("いきしちにひみりぎじぢびぴぃ", "い"),
        ("うくすつぬふむゆるぐずづぶぷぅゅ", "う"), ("えけせてねへめれげぜでべぺぇ", "え"),
        ("おこそとのほもよろをごぞどぼぽぉょ", "お"),
    ]
    private static let vowels: [Character: Character] = {
        var result: [Character: Character] = [:]
        for row in vowelRows {
            for letter in row.kana { result[letter] = row.vowel }
        }
        return result
    }()

    static func folded(_ kana: String) -> String {
        var result = ""
        var vowel: Character? = nil
        for original in kana {
            let letter = CaptionFixGuard.hiragana(original)
            if letter == "ー" {
                if result.last != "ー" { result.append("ー") }
                continue
            }
            // 前の音を伸ばしているだけの母音(おかあさん・おにいさん・こうえん・えいが・おおきい)
            if let vowel, letter == vowel || (vowel == "お" && letter == "う") || (vowel == "え" && letter == "い") {
                if result.last != "ー" { result.append("ー") }
                continue
            }
            result.append(letter)
            vowel = vowels[letter]
        }
        return result
    }

    /// 漢字かな交じりの文の読み(ひらがな)。調べられない所があれば nil
    static func hiragana(_ text: String) -> String? {
        #if canImport(Darwin)
        let source = text as CFString
        let range = CFRangeMake(0, CFStringGetLength(source))
        guard let tokenizer = CFStringTokenizerCreate(kCFAllocatorDefault, source, range,
                                                      CFOptionFlags(kCFStringTokenizerUnitWordBoundary),
                                                      NSLocale(localeIdentifier: "ja_JP") as CFLocale) else { return nil }
        var result = ""
        while !CFStringTokenizerAdvanceToNextToken(tokenizer).isEmpty {
            guard let latin = CFStringTokenizerCopyCurrentTokenAttribute(
                    tokenizer, CFOptionFlags(kCFStringTokenizerAttributeLatinTranscription)) as? String,
                  let kana = latin.applyingTransform(.latinToHiragana, reverse: false) else { return nil }
            result += kana
        }
        return result.isEmpty ? nil : result
        #else
        return nil
        #endif
    }
}
