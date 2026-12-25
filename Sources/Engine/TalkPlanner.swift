import Foundation

// =====================================================================
// 話のクリップの切り方(おまかせ編集。AutoEditor.build から呼ぶ)。
//
// 人が話している素材は、声や音のない「間」だけで切る。声かもしれない音の途中には、切れ目を置かない
// (1.12.137 までは 4 秒使って 2 秒飛ばす並びになり、「今、室蘭にいます」の「室蘭」のように言葉が欠けていた)。
//
//   1) まず全部の音を残し、間だけを詰める。音の前後には余白(room)を残し、詰めても少ししか縮まない間
//      (取り除く長さが minRemoval 未満)は切らない。頼まれた長さに収まる、いちばん大きい余白を探す
//   2) いちばん小さい余白でも収まらないときだけ、話のまとまり(1.5 秒以上の間で区切る。長いまとまりは
//      いちばん長い間で分ける)ごとに、点数の高い順に入るだけ入れる。入りきらないまとまりは、頭から、
//      間のある所までを使う。どのまとまりも、音の途中では切らない
//   3) 1 秒より短い切れ端は、前後の音のない所へ広げる。広げられなければ使わない
//
// 時刻はすべて元素材の秒(等速のクリップだけに使う)。動画は読まないので、数字だけで確かめられる
// (Tests/AutoEdit/TalkPlannerTests.swift)。
// =====================================================================

enum TalkPlanner {

    /// 1 本の素材
    struct Track {
        /// 使える範囲(元素材の秒)
        var lower: Double
        var upper: Double
        /// 声かもしれない音の区間(SpeechGuard.soundRuns)。この途中では切らない
        var runs: [ClosedRange<Double>]
        /// そのうち、声と確かめられた区間。入りきらないときに少し優先する
        var confirmed: [ClosedRange<Double>] = []
        /// 見どころの区間と点数(0...1)
        var scores: [(start: Double, end: Double, score: Double)] = []
        /// 必ず残す場面。重なる音は、長さを超えても残す
        var keeps: [ClosedRange<Double>] = []
    }

    struct Options {
        /// この長さ(秒)より短い間では切らない(言葉の中の小さな切れ目)
        var phraseGap = 0.25
        /// 入りきらないまとまりを途中で終えるとき、まずこの長さ以上の間を探す(文の終わりらしい所)
        var sentenceGap = 0.6
        /// この長さ以上の間で、話のまとまりを分ける
        var blockGap = 1.5
        /// これより長いまとまりは、いちばん長い間で分ける(秒)
        var maxBlock = 20.0
        /// 間を詰めても、取り除けるのがこの長さより短いなら切らない(少しだけ飛ぶ所を作らない)
        var minRemoval = 0.8
        /// 音の前後に残す余白の下限(秒)
        var roomMinimum = 0.3
        var roomMaximum = 60.0
        /// 入りきらない話を外したあとに、余った長さで余白を広げる上限(秒)。余った分を無音で埋めすぎない
        var roomAfterDrop = 1.0
        /// 素材ごとの、最初の切れ端の頭と最後の切れ端の終わりに残す余白の下限(秒)。
        /// ほかの素材とのつなぎ(ディゾルブなど)で音が重なる分
        var edgeRoom = 0.0
        /// 音がこの長さより短いまとまりは、ひと声(「うん」など)。入りきらないときは先に外す
        var blip = 0.6
        /// まとまりを途中で終えるとき、少なくともこの長さは残す(秒)
        var minRun = 2.5
        /// これより短い切れ端は、前後の音のない所へ広げる(秒)
        var minPiece = 1.0
        /// 頼まれた長さを超えてよい割合
        var tolerance = 0.03
        /// 外した音との間に残す余白(秒)
        var pad = 0.15
    }

    struct Outcome {
        /// 素材ごとの残す区間(元素材の秒。始まりの順)。tracks と同じ並び
        var pieces: [[ClosedRange<Double>]]
        /// 音の前後に残した余白(秒)
        var room: Double
        /// 話のまとまりの数と、そのうち入りきらずに丸ごと外した数
        var blockCount: Int
        var droppedBlocks: Int

        /// 残す長さの合計(秒)
        var total: Double {
            pieces.reduce(0.0) { sum, list in
                sum + list.reduce(0.0) { $0 + ($1.upperBound - $1.lowerBound) }
            }
        }
    }

    private struct Prepared {
        var lower: Double
        var upper: Double
        var runs: [ClosedRange<Double>]
    }

    /// 切れ端 1 つ(first...last は runs の番号)
    private struct Span {
        var start: Double
        var end: Double
        var first: Int
        var last: Int
    }

    private struct Block {
        var track: Int
        var first: Int
        var last: Int
        var score: Double
    }

    // MARK: - 計画

    /// budget: 残したい長さの合計(秒)。音がまったく無ければ nil
    static func plan(tracks: [Track], budget: Double, options: Options = Options()) -> Outcome? {
        guard budget > 0, !tracks.isEmpty else { return nil }
        let prepared = tracks.map {
            Prepared(lower: $0.lower, upper: $0.upper, runs: normalized($0.runs, lower: $0.lower, upper: $0.upper))
        }
        guard prepared.contains(where: { !$0.runs.isEmpty }) else { return nil }
        let limit = budget * (1 + options.tolerance)
        let least = max(options.pad, options.roomMinimum)

        // 必ず残す場面にかかる音(0.3 秒以上、短い音ならその半分以上が重なる)。長さに関係なく残す
        var forced: [[Bool]] = []
        for (t, item) in prepared.enumerated() {
            let keeps = tracks[t].keeps
            forced.append(item.runs.map { run -> Bool in
                let shared = overlap(run, keeps)
                return shared > 0.02 && shared >= min(0.3, (run.upperBound - run.lowerBound) * 0.5)
            })
        }

        // 話のまとまり
        var list: [Block] = []
        for (t, item) in prepared.enumerated() {
            for group in blocks(item.runs, options: options) {
                list.append(Block(track: t, first: group.first, last: group.last,
                                  score: score(first: group.first, last: group.last, track: tracks[t],
                                               runs: item.runs, options: options)))
            }
        }
        // 最初のまとまり(あいさつ・前置き)と最後のまとまり(しめの言葉)は残りやすくする
        if !list.isEmpty {
            list[0].score += 0.3
            if list.count > 1 { list[list.count - 1].score += 0.2 }
        }

        var kept: [[Bool]] = prepared.map { [Bool](repeating: true, count: $0.runs.count) }
        var room = least
        if length(prepared, kept: kept, room: least, options: options) <= limit {
            // 全部の音が入る: 頼まれた長さに収まる、いちばん大きい余白にする
            room = fittingRoom(prepared, kept: kept, limit: budget, least: least, options: options) ?? least
        } else {
            // 入りきらない: 話のまとまりごとに、入るだけ入れる
            kept = forced
            func mark(_ block: Block, through last: Int, in flags: inout [[Bool]]) {
                for i in block.first...last { flags[block.track][i] = true }
            }
            /// まとまりを丸ごと、入らなければ頭から間のある所まで(長い間を優先)入れる
            func take(_ block: Block) {
                var trial = kept
                mark(block, through: block.last, in: &trial)
                if trial == kept { return }
                if length(prepared, kept: trial, room: least, options: options) <= limit {
                    kept = trial
                    return
                }
                guard block.last > block.first else { return }
                let runs = prepared[block.track].runs
                for needed in [options.sentenceGap, options.phraseGap] {
                    for e in stride(from: block.last - 1, through: block.first, by: -1) {
                        if runs[e + 1].lowerBound - runs[e].upperBound < needed { continue }
                        if runs[e].upperBound - runs[block.first].lowerBound < options.minRun { break }
                        var shorter = kept
                        mark(block, through: e, in: &shorter)
                        if shorter == kept { return }
                        if length(prepared, kept: shorter, room: least, options: options) <= limit {
                            kept = shorter
                            return
                        }
                    }
                }
            }
            let ranked = list.indices.sorted {
                list[$0].score != list[$1].score ? list[$0].score > list[$1].score : $0 < $1
            }
            // まず素材ごとにいちばん良いまとまりを 1 つずつ(点数の高い素材から)、そのあと残りを点数の高い順に
            var order: [Int] = []
            var seenTracks = Set<Int>()
            for index in ranked where !seenTracks.contains(list[index].track) {
                seenTracks.insert(list[index].track)
                order.append(index)
            }
            order.append(contentsOf: ranked)
            var tried = Set<Int>()
            for index in order where !tried.contains(index) {
                tried.insert(index)
                take(list[index])
            }
            if !kept.contains(where: { $0.contains(true) }), let top = ranked.first {
                // 何も入らない(頼まれた長さが、いちばん短い話より短い): いちばん良いまとまりを、
                // 頭から最初の間まで使う(間が無ければ丸ごと)。音の途中では切らない
                let block = list[top]
                let runs = prepared[block.track].runs
                var end = block.last
                if block.last > block.first {
                    for e in block.first..<block.last
                    where runs[e + 1].lowerBound - runs[e].upperBound >= options.phraseGap
                        && runs[e].upperBound - runs[block.first].lowerBound >= options.minRun {
                        end = e
                        break
                    }
                }
                mark(block, through: end, in: &kept)
            }
            // 余った長さの分だけ余白を広げる(広げすぎない。余りは、ほかのクリップに回る)
            room = min(fittingRoom(prepared, kept: kept, limit: budget, least: least, options: options) ?? least,
                       max(least, options.roomAfterDrop))
        }

        // 切れ端にする。短すぎる切れ端は広げる
        var cut: [[Span]] = []
        for (t, item) in prepared.enumerated() {
            let raw = spans(runs: item.runs, kept: kept[t], room: room, lower: item.lower, upper: item.upper, options: options)
            cut.append(lengthened(raw, runs: item.runs, lower: item.lower, upper: item.upper, options: options))
        }
        // 広げても短い切れ端は使わない(必ず残す場面と、ほかに何も無いときは残す)
        func isForced(_ span: Span, track: Int) -> Bool {
            (span.first...span.last).contains { forced[track][$0] }
        }
        let count = cut.reduce(0) { $0 + $1.count }
        var longest: (track: Int, index: Int, length: Double)? = nil
        for (t, items) in cut.enumerated() {
            for (k, span) in items.enumerated() where span.end - span.start > (longest?.length ?? 0) {
                longest = (track: t, index: k, length: span.end - span.start)
            }
        }
        var pieces: [[ClosedRange<Double>]] = []
        for (t, items) in cut.enumerated() {
            var rows: [ClosedRange<Double>] = []
            for (k, span) in items.enumerated() where span.end > span.start {
                let short = span.end - span.start < options.minPiece - 0.05
                let only = count <= 1 || (longest?.track == t && longest?.index == k)
                if short, !only, !isForced(span, track: t) { continue }
                rows.append(span.start...span.end)
            }
            pieces.append(rows)
        }
        var dropped = 0
        for block in list where !(block.first...block.last).contains(where: { kept[block.track][$0] }) { dropped += 1 }
        return Outcome(pieces: pieces, room: room, blockCount: list.count, droppedBlocks: dropped)
    }

    // MARK: - 部品

    /// 重なり・ほぼ続き(0.05 秒以内)の区間をまとめ、使える範囲に収める(始まりの順)
    static func normalized(_ runs: [ClosedRange<Double>], lower: Double, upper: Double) -> [ClosedRange<Double>] {
        var result: [ClosedRange<Double>] = []
        for run in runs.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            let a = max(run.lowerBound, lower)
            let b = min(run.upperBound, upper)
            guard b - a >= 0.05 else { continue }
            if let last = result.last, a <= last.upperBound + 0.05 {
                result[result.count - 1] = last.lowerBound...max(last.upperBound, b)
            } else {
                result.append(a...b)
            }
        }
        return result
    }

    /// 話のまとまり(runs の番号の範囲)。blockGap 以上の間で分け、maxBlock より長いまとまりは、いちばん長い間
    /// (phraseGap 以上)で分ける
    private static func blocks(_ runs: [ClosedRange<Double>], options: Options) -> [(first: Int, last: Int)] {
        guard !runs.isEmpty else { return [] }
        var groups: [(first: Int, last: Int)] = []
        var start = 0
        if runs.count > 1 {
            for i in 1..<runs.count where runs[i].lowerBound - runs[i - 1].upperBound >= options.blockGap {
                groups.append((first: start, last: i - 1))
                start = i
            }
        }
        groups.append((first: start, last: runs.count - 1))
        var result: [(first: Int, last: Int)] = []
        var stack = Array(groups.reversed())
        while let group = stack.popLast() {
            if group.first == group.last
                || runs[group.last].upperBound - runs[group.first].lowerBound <= options.maxBlock {
                result.append(group)
                continue
            }
            var best = -1
            var bestGap = options.phraseGap - 1e-9
            for i in group.first..<group.last {
                let gap = runs[i + 1].lowerBound - runs[i].upperBound
                if gap > bestGap + 1e-9 {
                    best = i
                    bestGap = gap
                }
            }
            if best < 0 {
                result.append(group)
                continue
            }
            stack.append((first: best + 1, last: group.last))
            stack.append((first: group.first, last: best))
        }
        return result
    }

    /// range のうち list に入っている長さ(秒)
    private static func overlap(_ range: ClosedRange<Double>, _ list: [ClosedRange<Double>]) -> Double {
        var total = 0.0
        for item in list {
            let lo = max(range.lowerBound, item.lowerBound)
            let hi = min(range.upperBound, item.upperBound)
            if hi > lo { total += hi - lo }
        }
        return total
    }

    /// 話のまとまりの点数: 見どころの点数の平均(見どころの外は 0.15)に、長く話している・声と確かめられた分を足し、
    /// ひと声だけのまとまりは下げる
    private static func score(first: Int, last: Int, track: Track, runs: [ClosedRange<Double>], options: Options) -> Double {
        let start = runs[first].lowerBound
        let end = runs[last].upperBound
        let length = max(end - start, 0.01)
        var covered = 0.0
        var weighted = 0.0
        for item in track.scores {
            let lo = max(item.start, start)
            let hi = min(item.end, end)
            if hi > lo {
                covered += hi - lo
                weighted += (hi - lo) * item.score
            }
        }
        var value = min(1, (weighted + max(0, length - covered) * 0.15) / length)
        var sound = 0.0
        var sure = 0.0
        for i in first...last {
            sound += runs[i].upperBound - runs[i].lowerBound
            sure += overlap(runs[i], track.confirmed)
        }
        value += 0.1 * min(1, sound / 8)
        if sound > 0 { value += 0.2 * min(1, sure / sound) }
        if sound < options.blip { value -= 0.2 }
        return value
    }

    /// kept の音を残したときの切れ端。音の前後に room 秒を残し、取り除く長さが minRemoval より短い間は切らない。
    /// 外した音との間には、pad(間が短ければその半分)を残す。素材の最初と最後の切れ端の外側は edgeRoom 以上
    private static func spans(runs: [ClosedRange<Double>], kept: [Bool], room: Double, lower: Double, upper: Double,
                              options: Options) -> [Span] {
        let n = runs.count
        guard let firstKept = kept.firstIndex(of: true), let lastKept = kept.lastIndex(of: true) else { return [] }
        var result: [Span] = []
        var i = 0
        while i < n {
            guard kept[i] else {
                i += 1
                continue
            }
            let headRoom = i == firstKept ? max(room, options.edgeRoom) : room
            var start = lower
            if i == 0 {
                let gap = runs[0].lowerBound - lower
                if gap > headRoom + options.minRemoval { start = runs[0].lowerBound - headRoom }
            } else if kept[i - 1] {
                start = runs[i].lowerBound - room
            } else {
                let gap = runs[i].lowerBound - runs[i - 1].upperBound
                start = runs[i].lowerBound - min(headRoom, gap - min(options.pad, gap / 2))
            }
            var j = i
            var end = upper
            while true {
                let tailRoom = j == lastKept ? max(room, options.edgeRoom) : room
                if j == n - 1 {
                    let gap = upper - runs[j].upperBound
                    if gap > tailRoom + options.minRemoval { end = runs[j].upperBound + tailRoom }
                    break
                }
                let gap = runs[j + 1].lowerBound - runs[j].upperBound
                if kept[j + 1] {
                    if gap <= 2 * room + options.minRemoval {
                        j += 1
                        continue
                    }
                    end = runs[j].upperBound + room
                } else {
                    end = runs[j].upperBound + min(tailRoom, gap - min(options.pad, gap / 2))
                }
                break
            }
            result.append(Span(start: start, end: end, first: i, last: j))
            i = j + 1
        }
        return result
    }

    /// 残す長さの合計(秒)
    private static func length(_ prepared: [Prepared], kept: [[Bool]], room: Double, options: Options) -> Double {
        var total = 0.0
        for (t, item) in prepared.enumerated() {
            for span in spans(runs: item.runs, kept: kept[t], room: room, lower: item.lower, upper: item.upper, options: options) {
                total += span.end - span.start
            }
        }
        return total
    }

    /// limit に収まる、いちばん大きい余白(least 以上)。least でも収まらなければ nil
    private static func fittingRoom(_ prepared: [Prepared], kept: [[Bool]], limit: Double, least: Double,
                                    options: Options) -> Double? {
        if length(prepared, kept: kept, room: least, options: options) > limit { return nil }
        let most = max(least, options.roomMaximum)
        if length(prepared, kept: kept, room: most, options: options) <= limit { return most }
        var lo = least
        var hi = most
        for _ in 0..<26 {
            let mid = (lo + hi) / 2
            if length(prepared, kept: kept, room: mid, options: options) <= limit {
                lo = mid
            } else {
                hi = mid
            }
        }
        return lo
    }

    /// minPiece より短い切れ端を、前後の音のない所へ広げる(外した音・ほかの切れ端には入らない)。
    /// 広げて前の切れ端に届いたら 1 つにする
    private static func lengthened(_ list: [Span], runs: [ClosedRange<Double>], lower: Double, upper: Double,
                                   options: Options) -> [Span] {
        var result: [Span] = []
        for (k, original) in list.enumerated() {
            var span = original
            let need = options.minPiece - (span.end - span.start)
            if need > 0 {
                var left = lower
                if let previous = result.last, previous.last == span.first - 1 {
                    left = previous.end
                } else if span.first > 0 {
                    let gap = runs[span.first].lowerBound - runs[span.first - 1].upperBound
                    left = runs[span.first - 1].upperBound + min(options.pad, gap / 2)
                }
                var right = upper
                if k + 1 < list.count, list[k + 1].first == span.last + 1 {
                    right = list[k + 1].start
                } else if span.last + 1 < runs.count {
                    let gap = runs[span.last + 1].lowerBound - runs[span.last].upperBound
                    right = runs[span.last + 1].lowerBound - min(options.pad, gap / 2)
                }
                let back = min(need / 2, max(0, span.start - left))
                span.start -= back
                let forward = min(need - back, max(0, right - span.end))
                span.end += forward
                let more = min(need - back - forward, max(0, span.start - left))
                span.start -= more
            }
            if let previous = result.last, span.start <= previous.end + 0.01 {
                result[result.count - 1].end = max(previous.end, span.end)
                result[result.count - 1].last = span.last
                continue
            }
            result.append(span)
        }
        return result
    }
}
