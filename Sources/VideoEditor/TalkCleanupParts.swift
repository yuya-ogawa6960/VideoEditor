import Foundation

enum TalkCleanup {
    private static let sentenceEndings = ["ございます", "ます", "ました", "ません", "ましょう", "です", "でした", "でしょう", "ください"]
    private static let sentenceEndingParticles = ["ね", "よ", "よね", "か", "かね", "よな", "な"]
    static func endsAsSentence(_ text: String) -> Bool {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = t.last, "」』）)\"”’'】〕".contains(last) { t.removeLast() }
        guard let last = t.last else { return false }
        if "！？!?‼⁉".contains(last) { return true }
        if "、，,；;：:".contains(last) { return false }
        let hasJapanese = t.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) || (0x4E00...0x9FFF).contains($0.value) }
        // 英語など: 句点で終わっていれば文として終わっている
        if !hasJapanese { return ".…".contains(last) }
        var core = t
        while let c = core.last, "。．.…ー〜～ 　".contains(c) { core.removeLast() }
        for ending in sentenceEndings {
            if core.hasSuffix(ending) { return true }
            for particle in sentenceEndingParticles where core.hasSuffix(ending + particle) { return true }
        }
        return false
    }
    static func similarity(_ a: String, _ b: String) -> Double {
        let x = Array(a)
        let y = Array(b)
        let longest = max(x.count, y.count)
        guard longest > 0 else { return 1 }
        if x.isEmpty || y.isEmpty { return 0 }
        var previous = Array(0...y.count)
        var current = [Int](repeating: 0, count: y.count + 1)
        for i in 1...x.count {
            current[0] = i
            for j in 1...y.count {
                let cost = x[i - 1] == y[j - 1] ? 0 : 1
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
            }
            swap(&previous, &current)
        }
        return 1 - Double(previous[y.count]) / Double(longest)
    }
}
