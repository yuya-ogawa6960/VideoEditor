import Foundation

// =====================================================================
// 話のクリップの切り方(おまかせ編集。AutoEditor.build から呼ぶ)。
//
// 人が話している素材は、声や音のない「間」だけで切る。声かもしれない音の途中には、切れ目を置かない
// (1.12.137 までは 4 秒使って 2 秒飛ばす並びになり、文の途中の言葉が欠けていた)。
//
//   1) まず全部の音を残し、間だけを詰める。音の前後には余白(room)を残し、詰めても少ししか縮まない間
//      (取り除く長さが minRemoval 未満)は切らない。頼まれた長さに収まる、いちばん大きい余白を探す
//   2) いちばん小さい余白でも収まらないときだけ、話のまとまり(1.5 秒以上の間で区切る。長いまとまりは
//      いちばん長い間で分ける)ごとに、点数の高い順に入るだけ入れる。入りきらないまとまりは、頭から、
//      間のある所までを使う。どのまとまりも、音の途中では切らない
//   3) 1 秒より短い切れ端は、前後の音のない所へ広げる。広げられなければ使わない
//   4) 話していない所の「見せ場」(食べる・手を動かすなど。scenes)は、直前の音に続けて少し見せる。
//      入りきらないときも、長さの 5% までは見せ場に使う(その分、点数の低い話を外す。外れる話がその 2 倍を
//      超えるなら使わず、余りに入る分だけ見せる)。同じ点数の見せ場は、頭から順ではなく動画の全体から選ぶ。
//      見せ場のすぐあとの短い声(リアクション)は、先に外さない
//   5) 言い直しの前の回と、言いよどみ(drops。話した言葉から SpokenTidy が見つけた所)は、はじめから使わない
//      (必ず残す場面は別)。外した音の前の間は残し、あとの間は詰める(間が 2 つ並んで長くならないように)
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
        /// 話していない所の見せ場(食べる・手を動かすなど)。音の終わりから sceneReach 秒以内に始まり、
        /// 次の音までに終わる区間。直前の音を残すとき、続けて見せる
        var scenes: [ClosedRange<Double>] = []
        /// scenes を短くしたもの(同じ並び)。動きが落ち着く所まで見せると長い見せ場は、まずこの長さで入れて、余りがあれば伸ばす。
        /// 空なら短くしない
        var briefScenes: [ClosedRange<Double>] = []
        /// 使わない音(言い直しの前の回・言いよどみ。SpokenTidy)
        var drops: [SpokenTidy.Drop] = []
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
        /// 見せ場は、音の終わりからこの長さ(秒)以内に始まるものだけ使う
        var sceneReach = 0.6
        /// 入りきらないときに、見せ場のために取っておく長さの割合(頼まれた長さに対して)
        var sceneShare = 0.05
        /// 見せ場のすぐあとの話(リアクション)に足す点数
        var reaction = 0.05
    }

    struct Outcome {
        /// 素材ごとの残す区間(元素材の秒。始まりの順)。tracks と同じ並び
        var pieces: [[ClosedRange<Double>]]
        /// 音の前後に残した余白(秒)
        var room: Double
        /// 話のまとまりの数と、そのうち入りきらずに丸ごと外した数
        var blockCount: Int
        var droppedBlocks: Int
        /// 見せた見せ場の数
        var shownScenes: Int = 0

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
        /// 言い直し・言いよどみとして使わない音か(runs と同じ並び)
        var dropped: [Bool]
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
        var parted: [Prepared] = tracks.map { track in
            let parts = separated(normalized(track.runs, lower: track.lower, upper: track.upper), drops: track.drops)
            return Prepared(lower: track.lower, upper: track.upper, runs: parts.runs, dropped: parts.dropped)
        }
        guard parted.contains(where: { !$0.runs.isEmpty }) else { return nil }
        let limit = budget * (1 + options.tolerance)
        let least = max(options.pad, options.roomMinimum)

        // 必ず残す場面にかかる音(0.3 秒以上、短い音ならその半分以上が重なる)。長さに関係なく残す
        var forced: [[Bool]] = []
        for (t, item) in parted.enumerated() {
            let keeps = tracks[t].keeps
            forced.append(item.runs.map { run -> Bool in
                let shared = overlap(run, keeps)
                return shared > 0.02 && shared >= min(0.3, (run.upperBound - run.lowerBound) * 0.5)
            })
        }
        // 必ず残す場面の中は、言い直し・言いよどみでも外さない
        for t in parted.indices {
            for i in parted[t].runs.indices where forced[t][i] { parted[t].dropped[i] = false }
        }
        let prepared = parted
        guard prepared.contains(where: { $0.dropped.contains(false) }) else { return nil }

        // 見せ場: 直前の音の終わりから、続けて見せる長さ(秒)。extra[素材][音の番号]
        var extra: [[Double]] = []
        /// 見せ場を短くしたときの長さ(extra と同じ並び)
        var brief: [[Double]] = []
        var sceneList: [(track: Int, run: Int, score: Double)] = []
        for (t, item) in prepared.enumerated() {
            var row = [Double](repeating: 0, count: item.runs.count)
            var short = row
            let shorter = tracks[t].briefScenes
            for (k, scene) in tracks[t].scenes.enumerated() {
                let a = max(scene.lowerBound, item.lower)
                let b = min(scene.upperBound, item.upper)
                guard b - a >= 0.3 else { continue }
                for i in item.runs.indices {
                    let next = i + 1 < item.runs.count ? item.runs[i + 1].lowerBound : item.upper + 1
                    guard item.runs[i].upperBound <= a + 0.05, b <= next + 0.05 else { continue }
                    let value = min(b, next) - item.runs[i].upperBound
                    if a - item.runs[i].upperBound <= options.sceneReach, value > row[i] {
                        row[i] = value
                        short[i] = k < shorter.count ? min(value, shorter[k].upperBound - item.runs[i].upperBound) : value
                    }
                    break
                }
            }
            extra.append(row)
            brief.append(short)
            for (i, value) in row.enumerated() where value > 0 {
                let from = item.runs[i].upperBound
                // 点数は 0.001 刻みにそろえる(見どころのかかっていない見せ場を、同じ点数として扱う)
                let points = density(from: from, to: from + value, track: tracks[t])
                sceneList.append((track: t, run: i, score: (points * 1000 + 0.5).rounded(.down) / 1000))
            }
        }
        // 見せている見せ場の長さ(見せていなければ 0)。tails[素材][音の番号]
        var tails: [[Double]] = prepared.map { [Double](repeating: 0, count: $0.runs.count) }
        // 点数の高い順。同じ点数なら、動画の全体にばらけた順(頭の方の見せ場ばかりにならないように)
        let spread = sceneList.indices.map { spreadRank($0, count: sceneList.count) }
        let sceneOrder = sceneList.indices.sorted {
            sceneList[$0].score != sceneList[$1].score ? sceneList[$0].score > sceneList[$1].score : spread[$0] < spread[$1]
        }
        /// 見せ場を、点数の高い順に、長さに収まる分だけ lengths の長さで見せる(直前の音を残しているときだけ)
        func show(_ lengths: [[Double]], with flags: [[Bool]]) {
            for k in sceneOrder {
                let scene = sceneList[k]
                let value = lengths[scene.track][scene.run]
                guard flags[scene.track][scene.run], value > tails[scene.track][scene.run] + 0.001 else { continue }
                var trial = tails
                trial[scene.track][scene.run] = value
                if length(prepared, kept: flags, room: least, options: options, tails: trial) <= limit {
                    tails = trial
                }
            }
        }
        // 先に短いほう(brief)を入るだけ入れてから、余った長さで、動きが落ち着く所(extra)まで伸ばす。
        // はじめから長いまま入れると、入りきらない見せ場が丸ごと消える
        // 見せ場のために取っておく長さ(見せ場が無ければ 0)
        var wanted = 0.0
        for row in extra {
            for value in row { wanted += max(0, value - least) }
        }
        let reserve = min(wanted, options.sceneShare * budget)

        // 話のまとまり
        var list: [Block] = []
        for (t, item) in prepared.enumerated() {
            for group in blocks(item.runs, options: options) {
                // 言い直し・言いよどみだけのまとまりは、選ぶ相手に入れない
                guard (group.first...group.last).contains(where: { !item.dropped[$0] }) else { continue }
                var value = score(first: group.first, last: group.last, track: tracks[t], item: item, options: options)
                // 見せ場のすぐあとの声は、リアクション(「うん」「おいしい」など)。短くても先に外さない
                if group.first > 0, extra[t][group.first - 1] > 0 {
                    var sound = 0.0
                    for i in group.first...group.last where !item.dropped[i] {
                        sound += item.runs[i].upperBound - item.runs[i].lowerBound
                    }
                    value += options.reaction + (sound < options.blip ? 0.2 : 0)
                }
                list.append(Block(track: t, first: group.first, last: group.last, score: value))
            }
        }
        // 最初のまとまり(あいさつ・前置き)と最後のまとまり(しめの言葉)は残りやすくする
        if !list.isEmpty {
            list[0].score += 0.3
            if list.count > 1 { list[list.count - 1].score += 0.2 }
        }

        var kept: [[Bool]] = prepared.map { item in item.dropped.map { !$0 } }
        var room = least
        if length(prepared, kept: kept, room: least, options: options) <= limit - reserve {
            // 全部の音が入る: 見せ場を入るだけ入れ、頼まれた長さに収まる、いちばん大きい余白にする
            show(brief, with: kept)
            show(extra, with: kept)
            room = fittingRoom(prepared, kept: kept, limit: budget, least: least, options: options, tails: tails) ?? least
        } else {
            // 入りきらない: 話のまとまりごとに、入るだけ入れる
            kept = forced
            var cap = limit
            func mark(_ block: Block, through last: Int, in flags: inout [[Bool]]) {
                for i in block.first...last where !prepared[block.track].dropped[i] { flags[block.track][i] = true }
            }
            /// まとまりの中で、はじめに使う音の番号
            func opening(_ block: Block) -> Int {
                (block.first...block.last).first(where: { !prepared[block.track].dropped[$0] }) ?? block.first
            }
            /// まとまりを丸ごと、入らなければ頭から間のある所まで(長い間を優先)入れる
            func take(_ block: Block) {
                var trial = kept
                mark(block, through: block.last, in: &trial)
                if trial == kept { return }
                if length(prepared, kept: trial, room: least, options: options, tails: tails) <= cap {
                    kept = trial
                    return
                }
                guard block.last > block.first else { return }
                let runs = prepared[block.track].runs
                let head = opening(block)
                for needed in [options.sentenceGap, options.phraseGap] {
                    for e in stride(from: block.last - 1, through: head, by: -1) {
                        if runs[e + 1].lowerBound - runs[e].upperBound < needed { continue }
                        if runs[e].upperBound - runs[head].lowerBound < options.minRun { break }
                        var shorter = kept
                        mark(block, through: e, in: &shorter)
                        if shorter == kept { return }
                        if length(prepared, kept: shorter, room: least, options: options, tails: tails) <= cap {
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
            /// 点数の順に、入るだけ入れる
            func fill() {
                var tried = Set<Int>()
                for index in order where !tried.contains(index) {
                    tried.insert(index)
                    take(list[index])
                }
            }
            /// 残した音の長さの合計(秒)
            func sound(_ flags: [[Bool]]) -> Double {
                var total = 0.0
                for (t, item) in prepared.enumerated() {
                    for (i, run) in item.runs.enumerated() where flags[t][i] {
                        total += run.upperBound - run.lowerBound
                    }
                }
                return total
            }
            fill()
            if reserve > 0 {
                // 見せ場の分を空けて選び直す。そのために外れる話が多すぎる(空ける長さの 2 倍を超える)ときは、
                // 空けずに、余りに入る見せ場だけを見せる(短くまとめるときは話を優先)
                let plain = kept
                kept = forced
                cap = limit - reserve
                fill()
                if sound(kept) < sound(plain) - 2 * reserve { kept = plain }
                show(brief, with: kept)
                // 余った長さで、残りの話と見せ場を入れる
                cap = limit
                fill()
                show(brief, with: kept)
                show(extra, with: kept)
            }
            if !kept.contains(where: { $0.contains(true) }), let top = ranked.first {
                // 何も入らない(頼まれた長さが、いちばん短い話より短い): いちばん良いまとまりを、
                // 頭から最初の間まで使う(間が無ければ丸ごと)。音の途中では切らない
                let block = list[top]
                let runs = prepared[block.track].runs
                let head = opening(block)
                var end = block.last
                if block.last > head {
                    for e in head..<block.last
                    where runs[e + 1].lowerBound - runs[e].upperBound >= options.phraseGap
                        && runs[e].upperBound - runs[head].lowerBound >= options.minRun {
                        end = e
                        break
                    }
                }
                mark(block, through: end, in: &kept)
            }
            // 余った長さの分だけ余白を広げる(広げすぎない。余りは、ほかのクリップに回る)
            room = min(fittingRoom(prepared, kept: kept, limit: budget, least: least, options: options, tails: tails) ?? least,
                       max(least, options.roomAfterDrop))
        }

        // 切れ端にする。短すぎる切れ端は広げる
        var cut: [[Span]] = []
        for (t, item) in prepared.enumerated() {
            let raw = spans(item, kept: kept[t], room: room, options: options, tails: tails[t])
            cut.append(lengthened(raw, runs: item.runs, lower: item.lower, upper: item.upper, options: options))
        }
        // 広げても短い切れ端は使わない(必ず残す場面と、ほかに何も無いときは残す)
        func isForced(_ span: Span, track: Int) -> Bool {
            (span.first...span.last).contains { forced[track][$0] }
        }
        /// 言い直し・言いよどみを外した所のすぐ隣か(短くても、続いている話の一部なので外さない)
        func isBesideDrop(_ span: Span, track: Int) -> Bool {
            let dropped = prepared[track].dropped
            return (span.first > 0 && dropped[span.first - 1])
                || (span.last + 1 < dropped.count && dropped[span.last + 1])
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
                if short, !only, !isForced(span, track: t), !isBesideDrop(span, track: t) { continue }
                rows.append(span.start...span.end)
            }
            pieces.append(rows)
        }
        var dropped = 0
        for block in list where !(block.first...block.last).contains(where: { kept[block.track][$0] }) { dropped += 1 }
        var shown = 0
        for row in tails {
            for value in row where value > 0 { shown += 1 }
        }
        return Outcome(pieces: pieces, room: room, blockCount: list.count, droppedBlocks: dropped, shownScenes: shown)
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

    /// 言い直し・言いよどみ(drops)の所で音を分ける。ひと続きに見える音でも、その前・その所・そのあとの 3 つにする。
    /// dropped: その所か(runs と同じ並び)
    static func separated(_ runs: [ClosedRange<Double>],
                          drops: [SpokenTidy.Drop]) -> (runs: [ClosedRange<Double>], dropped: [Bool]) {
        guard !drops.isEmpty else { return (runs, [Bool](repeating: false, count: runs.count)) }
        let sorted = drops.sorted { $0.start < $1.start }
        var parts: [ClosedRange<Double>] = []
        var flags: [Bool] = []
        func add(_ from: Double, _ to: Double, _ isDropped: Bool) {
            guard to - from >= 0.05 else { return }
            parts.append(from...to)
            flags.append(isDropped)
        }
        for run in runs {
            var cursor = run.lowerBound
            for drop in sorted where min(run.upperBound, drop.end) - max(run.lowerBound, drop.start) > 0.02 {
                add(cursor, min(run.upperBound, drop.before), false)
                add(max(run.lowerBound, drop.start), min(run.upperBound, drop.end), true)
                cursor = max(cursor, drop.after)
            }
            add(cursor, run.upperBound, false)
        }
        return (parts, flags)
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

    /// 話していない間(minimumGap 秒以上)の頭を、見せ場にする(食べる・手を動かすなど、言葉のあとの動き)。
    /// 長さは間の 4 割(shortest〜longest 秒)。runs は normalized 済みの音、upper は素材の終わり。
    /// settled: 間のはじめの動きが落ち着く所(元素材の秒。QuietAction.settles)。動きの途中(食べかけ・持ち上げかけ)で
    /// 切らないように、そこまで見せる。動きが無い・なかなか落ち着かないときは nil
    static func quietScenes(after runs: [ClosedRange<Double>], upper: Double, minimumGap: Double = 3.0,
                            shortest: Double = 1.2, longest: Double = 2.0,
                            settled: (ClosedRange<Double>) -> Double? = { _ in nil }) -> [ClosedRange<Double>] {
        var result: [ClosedRange<Double>] = []
        for (i, run) in runs.enumerated() {
            let next = i + 1 < runs.count ? runs[i + 1].lowerBound : upper
            let gap = next - run.upperBound
            guard gap >= minimumGap else { continue }
            var end = run.upperBound + min(longest, max(shortest, gap * 0.4))
            if let calm = settled(run.upperBound...next), calm > end { end = min(calm, next) }
            result.append(run.upperBound...end)
        }
        return result
    }

    /// 0..<count の番号を、全体にばらけた順に並べるための数(番号の 2 進数を逆さに読んだ数)
    private static func spreadRank(_ index: Int, count: Int) -> Int {
        var bits = 0
        while (1 << bits) < count { bits += 1 }
        var result = 0
        for b in 0..<bits where index & (1 << b) != 0 {
            result |= 1 << (bits - 1 - b)
        }
        return result
    }

    /// from〜to の見どころの点数の平均(見どころの外は 0.15)
    private static func density(from: Double, to: Double, track: Track) -> Double {
        let length = max(to - from, 0.01)
        var covered = 0.0
        var weighted = 0.0
        for item in track.scores {
            let lo = max(item.start, from)
            let hi = min(item.end, to)
            if hi > lo {
                covered += hi - lo
                weighted += (hi - lo) * item.score
            }
        }
        return min(1, (weighted + max(0, (to - from) - covered) * 0.15) / length)
    }

    /// 話のまとまりの点数: 見どころの点数の平均(見どころの外は 0.15)に、長く話している・声と確かめられた分を足し、
    /// ひと声だけのまとまりは下げる(使わない音は数えない)
    private static func score(first: Int, last: Int, track: Track, item: Prepared, options: Options) -> Double {
        let runs = item.runs
        let start = runs[first].lowerBound
        let end = runs[last].upperBound
        let length = max(end - start, 0.01)
        var covered = 0.0
        var weighted = 0.0
        for part in track.scores {
            let lo = max(part.start, start)
            let hi = min(part.end, end)
            if hi > lo {
                covered += hi - lo
                weighted += (hi - lo) * part.score
            }
        }
        var value = min(1, (weighted + max(0, length - covered) * 0.15) / length)
        var sound = 0.0
        var sure = 0.0
        for i in first...last where !item.dropped[i] {
            sound += runs[i].upperBound - runs[i].lowerBound
            sure += overlap(runs[i], track.confirmed)
        }
        value += 0.1 * min(1, sound / 8)
        if sound > 0 { value += 0.2 * min(1, sure / sound) }
        if sound < options.blip { value -= 0.2 }
        return value
    }

    /// kept の音を残したときの切れ端。音の前後に room 秒を残し、取り除く長さが minRemoval より短い間は切らない。
    /// 外した音との間には、pad(間が短ければその半分)を残す。素材の最初と最後の切れ端の外側は edgeRoom 以上。
    /// tails[i] > 0 の音は、そのあとの見せ場までを続けて残す(余白がそれより大きければ余白の方)
    private static func spans(_ item: Prepared, kept: [Bool], room: Double, options: Options,
                              tails: [Double]? = nil) -> [Span] {
        let runs = item.runs
        let lower = item.lower
        let upper = item.upper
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
                let most = gap - min(options.pad, gap / 2)
                // 言い直し・言いよどみを外したあとは、その前の間が残っているので、頭の余白は pad までにする
                let afterDrop = item.dropped[i - 1] && i != firstKept
                start = runs[i].lowerBound - min(headRoom, afterDrop ? min(options.pad, most) : most)
            }
            var j = i
            var end = upper
            while true {
                let scene = tails?[j] ?? 0
                let tailRoom = max(j == lastKept ? max(room, options.edgeRoom) : room, scene)
                if j == n - 1 {
                    let gap = upper - runs[j].upperBound
                    if gap > tailRoom + options.minRemoval { end = runs[j].upperBound + tailRoom }
                    break
                }
                let gap = runs[j + 1].lowerBound - runs[j].upperBound
                if kept[j + 1] {
                    let inner = max(room, scene)
                    if gap <= inner + room + options.minRemoval {
                        j += 1
                        continue
                    }
                    end = runs[j].upperBound + inner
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
    private static func length(_ prepared: [Prepared], kept: [[Bool]], room: Double, options: Options,
                               tails: [[Double]]? = nil) -> Double {
        var total = 0.0
        for (t, item) in prepared.enumerated() {
            for span in spans(item, kept: kept[t], room: room, options: options, tails: tails?[t]) {
                total += span.end - span.start
            }
        }
        return total
    }

    /// limit に収まる、いちばん大きい余白(least 以上)。least でも収まらなければ nil
    private static func fittingRoom(_ prepared: [Prepared], kept: [[Bool]], limit: Double, least: Double,
                                    options: Options, tails: [[Double]]? = nil) -> Double? {
        if length(prepared, kept: kept, room: least, options: options, tails: tails) > limit { return nil }
        let most = max(least, options.roomMaximum)
        if length(prepared, kept: kept, room: most, options: options, tails: tails) <= limit { return most }
        var lo = least
        var hi = most
        for _ in 0..<26 {
            let mid = (lo + hi) / 2
            if length(prepared, kept: kept, room: mid, options: options, tails: tails) <= limit {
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
