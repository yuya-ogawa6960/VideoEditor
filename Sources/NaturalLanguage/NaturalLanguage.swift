import Foundation

// Apple の NaturalLanguage の、試験用の簡単な代わり(字の種類の変わり目と、よくある助詞で単語に分ける。文は句点で分ける)
public struct NLLanguage: Equatable, Sendable {
    public static let japanese = NLLanguage()
    public static let english = NLLanguage()
}

public enum NLTokenUnit { case word, sentence }

public final class NLTokenizer {
    public struct Attributes {}
    public var string: String?
    private let unit: NLTokenUnit
    public init(unit: NLTokenUnit) { self.unit = unit }
    public func setLanguage(_ language: NLLanguage) {}

    private static func kind(_ c: Character) -> Int {
        guard let v = c.unicodeScalars.first?.value else { return 0 }
        if c.isWhitespace { return 0 }
        if (0x3041...0x3096).contains(v) { return 1 }
        if (0x30A1...0x30FC).contains(v) { return 2 }
        if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) || v == 0x3005 { return 3 }
        if c.isNumber { return 4 }
        if c.isLetter || c == "'" || c == "’" { return 5 }
        return 0
    }

    private static let particles: Set<String> = ["は", "が", "を", "に", "の", "で", "と", "も", "へ", "や"]

    public func enumerateTokens(in range: Range<String.Index>, using block: (Range<String.Index>, Attributes) -> Bool) {
        guard let string else { return }
        if unit == .sentence {
            var start = range.lowerBound
            var i = range.lowerBound
            while i < range.upperBound {
                let next = string.index(after: i)
                if "。！？!?\n".contains(string[i]) {
                    var end = next
                    while end < range.upperBound, "。！？!?\n ".contains(string[end]) { end = string.index(after: end) }
                    if !block(start..<end, Attributes()) { return }
                    start = end
                    i = end
                    continue
                }
                i = next
            }
            if start < range.upperBound { _ = block(start..<range.upperBound, Attributes()) }
            return
        }
        var i = range.lowerBound
        while i < range.upperBound {
            let kind = Self.kind(string[i])
            if kind == 0 { i = string.index(after: i); continue }
            var end = string.index(after: i)
            if !(kind == 1 && Self.particles.contains(String(string[i])) && i > range.lowerBound && Self.kind(string[string.index(before: i)]) != 1) {
                while end < range.upperBound, Self.kind(string[end]) == kind { end = string.index(after: end) }
            }
            if !block(i..<end, Attributes()) { return }
            i = end
        }
    }
}
