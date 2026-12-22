import SwiftUI

struct VM2LineMemory: Codable {
    static let key = "vm.w2.line.samples"
    static let enabled = "vm.w2.line.enabled"
    // 一覧の入力中は本文をメモリ内だけに保ち、確定した改行だけを既存の学習処理に渡す。
    struct InlineEdit {
        let id: UUID
        let before: String
        let after: String

        init(previous: InlineEdit?, cue: SubtitleCue, after: String) {
            id = cue.id
            if let previous, previous.matches(cue) {
                before = previous.before
            } else {
                before = cue.text
            }
            self.after = after
        }

        func matches(_ cue: SubtitleCue) -> Bool {
            cue.id == id && cue.text == after
        }
    }

    struct Sample: Codable {
        let id: UUID
        let width: Int
        let punctuation: Bool
    }
    var samples: [Sample] = []
    static func read(_ data: Data?) -> Self {
        guard let data, let item = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return item
    }
    static func boundary(_ c: Character) -> Bool {
        c.isWhitespace || "、。！？,.!?，".contains(c)
    }
    mutating func learn(_ id: UUID, _ old: String, _ new: String) {
        guard old != new, old.filter({ !$0.isWhitespace }) == new.filter({ !$0.isWhitespace }) else { return }
        let lines = new.components(separatedBy: "\n")
        samples.removeAll { $0.id == id }
        guard lines.count == 2, (4...40).contains(lines[0].count), !lines[1].isEmpty,
              let last = lines[0].last else { return }
        samples.append(Sample(id: id, width: lines[0].count, punctuation: Self.boundary(last)))
        samples = Array(samples.suffix(15))
    }
    var width: Int? {
        let lengths = samples.map(\.width).sorted()
        guard lengths.count >= 3 else { return nil }
        let middle = lengths[lengths.count / 2]
        return lengths.filter { abs($0 - middle) <= 2 }.count * 3 >= lengths.count * 2 ? middle : nil
    }
    static func prohibitedStart(_ c: Character) -> Bool {
        guard let first = String(c).precomposedStringWithCompatibilityMapping.first else { return true }
        return "、。!?,.ーぁぃぅぇぉっゃゅょゎゕゖァィゥェォッャュョヮヵヶㇰㇱㇲㇳㇴㇵㇶㇷㇸㇹㇺㇻㇼㇽㇾㇿ」』】〕〉》〗〙〛)]}’”".contains(first)
    }
    func wrap(_ text: String) -> String {
        guard let width, !text.contains("\n"), text.count > width + 1, text.count <= width * 2 else { return text }
        let chars = Array(text)
        let candidates = (max(2,text.count - width)...width).reversed().filter { i in
            guard let next = chars[i...].first(where: { !$0.isWhitespace }),
                  !Self.prohibitedStart(next) else { return false }
            return !(chars[i-1].isASCII && chars[i].isASCII && !Self.boundary(chars[i-1]))
        }
        let punctuated = samples.filter(\.punctuation).count * 2 >= samples.count
        guard let i = (punctuated ? candidates.first(where: { Self.boundary(chars[$0-1]) }) : nil) ?? candidates.first else { return text }
        return String(chars.prefix(i)) + "\n" + String(chars.dropFirst(i))
    }
    static func observe(_ id: UUID, _ old: String, _ new: String) {
        let db = UserDefaults.standard
        guard db.bool(forKey: enabled), old != new else { return }
        var item = read(db.data(forKey: key))
        item.learn(id, old, new)
        if let data = try? JSONEncoder().encode(item) { db.set(data, forKey: key) }
    }
    static func apply(_ cues: [SubtitleCue]) -> [SubtitleCue] {
        guard UserDefaults.standard.bool(forKey: enabled) else { return cues }
        let memory = read(UserDefaults.standard.data(forKey: key))
        guard memory.width != nil else { return cues }
        return cues.map { cue in
            var copy = cue
            copy.text = memory.wrap(cue.text)
            return copy
        }
    }
}

struct VM2LineControls: View {
    @AppStorage(VM2LineMemory.enabled) private var enabled = false
    @AppStorage(VM2LineMemory.key) private var data = Data()
    var body: some View {
        Toggle("改行の好みを覚える", isOn: $enabled)
            .tint(VM.Palette.accent)
        if enabled {
            if let width = VM2LineMemory.read(data).width {
                Text("次の自動字幕は、一覧で1行約\(width)文字にします。")
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.textSecondary)
            } else {
                Text("一覧か詳細で、本文を変えずに字幕を2行に分けてください。1行目が4〜40文字で、同じくらいの長さの改行が3件以上そろうと学習します。")
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.textSecondary)
            }
            Text("動画では画面に合わせて折り返すため、一覧と改行位置が異なることがあります。")
                .font(VM.Font.caption)
                .foregroundStyle(VM.Palette.textSecondary)
            Button("改行の記録を消す") { data = Data() }
                .tint(VM.Palette.danger)
                .disabled(data.isEmpty)
        }
    }
}
