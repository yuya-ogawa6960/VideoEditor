import SwiftUI

// MARK: - 前の稿との違い
//
// 「第 1 稿から何を変えましたか」に答えるための一覧。
// 保存してある前の稿(ホームの控え)と今の作品を、編集データの上で比べる。
// 比べるのは、長さ・カットの数・字幕・画面の文字・BGM・冒頭の PR だけ。
// 色や映像の中身の違いは分からないので、一覧に無いことは「変えていない」を意味しない。

enum JobDiff {
    enum Kind: String, Equatable {
        case length, cuts, caption, text, music, label
    }

    struct Row: Identifiable, Equatable {
        var id: Int
        var kind: Kind
        var title: String
        /// 今の作品で見る所(出力の秒)。消した所など、今の作品に無いものは nil
        var time: Double? = nil
    }

    static let limit = 30

    static func rows(old: ProjectSnapshot, new: ProjectSnapshot) -> [Row] {
        var result: [Row] = []
        func add(_ kind: Kind, _ title: String, _ time: Double? = nil) {
            result.append(Row(id: result.count, kind: kind, title: title, time: time))
        }

        // 長さ
        let a = CompositionBuilder.playbackDuration(for: old)
        let b = CompositionBuilder.playbackDuration(for: new)
        if abs(a - b) >= 0.5 {
            add(.length, String(localized: "長さ \(SponsorCheck.seconds(a)) → \(SponsorCheck.seconds(b))"))
        }

        // カットの数
        if old.clips.count != new.clips.count {
            add(.cuts, String(localized: "カットの数 \(old.clips.count) → \(new.clips.count)"))
        }

        // 字幕と画面の文字
        for change in textChanges(
            old: old.subtitles.map { ($0.start, $0.text) },
            new: new.subtitles.map { ($0.start, $0.text) }
        ) {
            add(.caption, title(change, removed: String(localized: "字幕を削除")), change.time)
        }

        for change in textChanges(
            old: old.textClips.filter { !$0.isSticker }.map { ($0.start, $0.text) },
            new: new.textClips.filter { !$0.isSticker }.map { ($0.start, $0.text) }
        ) {
            add(.text, title(change, removed: String(localized: "テキストを削除")), change.time)
        }

        // 同じ文字のまま、出す時刻だけを動かしたもの。
        // 長さやカットの数が変わった稿では、カットで全体がずれただけかどうかを見分けられないので出さない。
        if abs(a - b) < 0.5, old.clips.count == new.clips.count {
            for move in moves(
                old: old.textClips.filter { !$0.isSticker }.map { ($0.start, $0.text) },
                new: new.textClips.filter { !$0.isSticker }.map { ($0.start, $0.text) }
            ) {
                add(.text, String(localized: "「\(short(move.text))」を \(SponsorCheck.clock(move.from)) → \(SponsorCheck.clock(move.to)) に移動"), move.to)
            }
        }

        // BGM
        let before = VideoPattern.Music(old)
        let after = VideoPattern.Music(new)
        if before.enabled != after.enabled {
            add(.music, after.enabled ? String(localized: "BGM を追加") : String(localized: "BGM を削除"))
        } else if after.enabled {
            if old.audio.bgmURL?.lastPathComponent != new.audio.bgmURL?.lastPathComponent {
                add(.music, String(localized: "BGM の曲を変更"))
            }
            if abs(before.volume - after.volume) >= 0.03 {
                add(.music, String(localized: "BGM の音量 \(Int((before.volume * 100).rounded()))% → \(Int((after.volume * 100).rounded()))%"))
            }
        }

        // 冒頭の PR
        let hadLabel = openingLabel(old)
        let hasLabel = openingLabel(new)
        if hadLabel == nil, let hasLabel {
            add(.label, String(localized: "冒頭に PR を \(SponsorCheck.seconds(hasLabel)) 表示"), 0)
        } else if hadLabel != nil, hasLabel == nil {
            add(.label, String(localized: "冒頭の PR 表示を削除"))
        } else if let hadLabel, let hasLabel, abs(hadLabel - hasLabel) >= 0.1 {
            add(.label, String(localized: "冒頭の PR 表示 \(SponsorCheck.seconds(hadLabel)) → \(SponsorCheck.seconds(hasLabel))"), 0)
        }

        return result
    }

    /// 一覧に出す分(多すぎるときは先頭から limit 件)と、出さなかった件数
    static func shown(_ rows: [Row]) -> (rows: [Row], hidden: Int) {
        (Array(rows.prefix(limit)), max(0, rows.count - limit))
    }

    // MARK: 文字の違い

    struct TextChange: Equatable {
        var old: String?
        var new: String?
        var time: Double?
    }

    /// 同じ文の字幕は「変わっていない」とみなす(カットで時刻がずれても数えない)。
    /// 残った文は、時刻の近いもの同士を「書き換え」として組にする。
    static func textChanges(
        old: [(time: Double, text: String)],
        new: [(time: Double, text: String)]
    ) -> [TextChange] {
        func clean(_ text: String) -> String {
            text.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // 同じ文を 1 つずつ打ち消す
        var counts: [String: Int] = [:]
        for item in old { counts[clean(item.text), default: 0] += 1 }

        var added: [(time: Double, text: String)] = []
        for item in new.sorted(by: { $0.time < $1.time }) {
            let key = clean(item.text)
            if let n = counts[key], n > 0 {
                counts[key] = n - 1
            } else if !key.isEmpty {
                added.append((item.time, key))
            }
        }

        var removed: [(time: Double, text: String)] = []
        for item in old.sorted(by: { $0.time < $1.time }) {
            let key = clean(item.text)
            if let n = counts[key], n > 0, !key.isEmpty {
                counts[key] = n - 1
                removed.append((item.time, key))
            }
        }

        var result: [TextChange] = []
        for item in added {
            // 5 秒以内でいちばん近い「消えた文」を、書き換え前の文とみなす
            var best: Int?
            for i in removed.indices where abs(removed[i].time - item.time) <= 5 {
                if best == nil || abs(removed[i].time - item.time) < abs(removed[best!].time - item.time) {
                    best = i
                }
            }
            if let best {
                result.append(TextChange(old: removed[best].text, new: item.text, time: item.time))
                removed.remove(at: best)
            } else {
                result.append(TextChange(old: nil, new: item.text, time: item.time))
            }
        }

        for item in removed {
            result.append(TextChange(old: item.text, new: nil, time: nil))
        }

        return result
    }

    struct Move: Equatable {
        var text: String
        var from: Double
        var to: Double
    }

    /// 同じ文の文字を時刻の順に 1 つずつ組にして、1 秒以上動いたものを返す。
    /// 同じ文の数が前後で違うときは、どれが動いたか決められないので数えない(追加・削除として出る)。
    static func moves(
        old: [(time: Double, text: String)],
        new: [(time: Double, text: String)]
    ) -> [Move] {
        func grouped(_ items: [(time: Double, text: String)]) -> [String: [Double]] {
            var result: [String: [Double]] = [:]
            for item in items {
                let key = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !key.isEmpty else { continue }
                result[key, default: []].append(item.time)
            }
            return result.mapValues { $0.sorted() }
        }

        let before = grouped(old)
        let after = grouped(new)
        var result: [Move] = []

        for (text, times) in after {
            guard let earlier = before[text], earlier.count == times.count else { continue }
            for (from, to) in zip(earlier, times) where abs(to - from) >= 1 {
                result.append(Move(text: text, from: from, to: to))
            }
        }

        return result.sorted { ($0.to, $0.text) < ($1.to, $1.text) }
    }

    private static func short(_ text: String) -> String {
        let line = text.replacingOccurrences(of: "\n", with: " ")
        return line.count > 24 ? String(line.prefix(24)) + "…" : line
    }

    private static func title(_ change: TextChange, removed: String) -> String {
        switch (change.old, change.new) {
        case let (old?, new?):
            return String(localized: "「\(short(old))」→「\(short(new))」")
        case let (nil, new?):
            return String(localized: "「\(short(new))」を追加")
        case let (old?, nil):
            return removed + String(localized: "「\(short(old))」")
        default:
            return removed
        }
    }

    private static func openingLabel(_ s: ProjectSnapshot) -> Double? {
        s.textClips.first {
            $0.start <= 0.05 &&
            $0.text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == "PR"
        }?.duration
    }
}

// MARK: - 納品前の確認に出す一覧

struct JobDiffSection: View {
    let number: Int
    let rows: [JobDiff.Row]
    /// 確認文に 1 行足す
    let onAdd: (String) -> Void

    var body: some View {
        let list = JobDiff.shown(rows)
        Section {
            if list.rows.isEmpty {
                Text("字幕・テキスト・BGM・長さに違いは見つかりませんでした。")
                    .font(.footnote)
            }
            ForEach(list.rows) { row in
                Button {
                    onAdd(row.title)
                } label: {
                    Label {
                        Text(verbatim: row.title)
                    } icon: {
                        Image(systemName: "plus")
                    }
                }
            }
            if list.hidden > 0 {
                Text("ほか \(list.hidden) 件")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("第\(number)稿との違い(必要なものだけ追記)")
        } footer: {
            Text("編集データの上で比べています。色や映像そのものの違いは一覧に出ません。")
        }
    }
}
