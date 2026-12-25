import Foundation

// =====================================================================
// 読み方の登録(読み上げ用)。
//
// 「家系ラーメン」を「けけいラーメン」と読むように、読み上げの声(端末・OpenAI・Google)が
// 読み間違える言葉を「いえけいラーメン」のような読みで登録しておき、声に渡す直前にだけ置き換える。
// 画面の文章・字幕はそのまま。端末に保存し、プロジェクトをまたいで使う。
// =====================================================================

struct ReadingEntry: Codable, Identifiable, Equatable {
    var id = UUID()
    /// 文章に書く形(家系ラーメン)
    var word: String
    /// 読ませたい形(いえけいラーメン)
    var reading: String
}

enum ReadingDictionary {
    private static let storageKey = "speech.readingDictionary"

    static func load() -> [ReadingEntry] {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let entries = try? JSONDecoder().decode([ReadingEntry].self, from: data) else { return [] }
        return entries
    }

    static func save(_ entries: [ReadingEntry]) {
        if let data = try? JSONEncoder().encode(entries) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }

    /// 登録する(同じ言葉があれば読みを新しいものにする)
    static func add(word: String, reading: String) {
        let key = word.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = reading.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !value.isEmpty, key != value else { return }
        var entries = load()
        if let i = entries.firstIndex(where: { $0.word == key }) {
            entries[i].reading = value
        } else {
            entries.append(ReadingEntry(word: key, reading: value))
        }
        save(entries)
    }

    /// 登録を 1 回だけ読んで、たくさんの文に使うためのもの(字幕の行ごとに読み直さない)
    struct Table {
        /// 長い言葉から並べたもの
        private let entries: [ReadingEntry]

        init(_ entries: [ReadingEntry]) {
            self.entries = entries
                .filter { !$0.word.isEmpty && !$0.reading.isEmpty }
                .sorted { $0.word.count > $1.word.count }
        }

        /// 声に渡す文章にする(長い言葉から置き換える。「家系ラーメン」を「家系」より先に)
        func apply(to text: String) -> String {
            var result = text
            for entry in entries where result.contains(entry.word) {
                result = result.replacingOccurrences(of: entry.word, with: entry.reading)
            }
            return result
        }
    }

    static func table() -> Table { Table(load()) }

    /// 声に渡す文章にする
    static func apply(to text: String) -> String {
        table().apply(to: text)
    }
}
