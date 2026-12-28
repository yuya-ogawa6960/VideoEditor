import Foundation

// =====================================================================
// おまかせ編集の「場面」: 素材のクリップを数秒ずつに分けたもの。
//   - 「必ず残す場面」を選ぶ画面(AutoEditKeepPickerView)のタイル
//   - 「カットした場面」の一覧(AutoEditReport.cutScenes)の行
// できあがりのクリップが元のどのクリップのどこか(ClipOrigin)と、
// 場面を並びのどこに入れるか(ScenePlacement)もここで決める。
// =====================================================================

extension Clip {
    /// 逆再生で見せているか(逆再生済みのファイルがあるときだけ)
    var showsReversed: Bool { isReversed && reversedURL != nil }

    /// クリップの頭からの出力秒 → そのとき画面に出ている元素材の秒(逆再生は後ろから進む)
    func shownSourceTime(atOutputOffset offset: Double) -> Double {
        let source = sourceTime(atOutputOffset: offset)
        return showsReversed ? startTime + endTime - source : source
    }

    /// 元素材の区間が画面に出ている所(クリップの頭からの出力秒)
    func shownOutputRange(from: Double, to: Double) -> (start: Double, end: Double) {
        guard showsReversed else { return (outputOffset(atSourceTime: from), outputOffset(atSourceTime: to)) }
        return (outputOffset(atSourceTime: startTime + endTime - to), outputOffset(atSourceTime: startTime + endTime - from))
    }
}

/// 素材の中の 1 場面(元素材上の秒)
struct AutoEditScene: Identifiable, Equatable {
    /// スナップショットのクリップの番号
    var clipIndex: Int
    var clipID: UUID
    var start: Double
    var end: Double
    /// ここで話している言葉(字幕から。無ければ空)
    var text: String = ""

    var id: String { "\(clipIndex)-\(Int((start * 100).rounded()))" }
    var duration: Double { max(0, end - start) }
}

enum AutoEditScenes {
    struct Line: Equatable {
        var start: Double
        var end: Double
        var text: String
    }

    /// クリップごとの言葉(元素材上の秒)
    static func lines(in snapshot: ProjectSnapshot) -> [[Line]] {
        let layout = CompositionBuilder.timelineLayout(for: snapshot)
        let cues = snapshot.subtitles.sorted { $0.start < $1.start }
        return snapshot.clips.enumerated().map { index, clip in
            guard index < layout.count else { return [] }
            let placement = layout[index]
            var result: [Line] = []
            for cue in cues where cue.end > placement.start + 0.02 && cue.start < placement.end - 0.02 {
                let text = cue.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                let a = clip.shownSourceTime(atOutputOffset: max(0, cue.start - placement.start))
                let b = clip.shownSourceTime(atOutputOffset: max(0, min(cue.end, placement.end) - placement.start))
                if a != b { result.append(Line(start: min(a, b), end: max(a, b), text: text)) }
            }
            return clip.showsReversed ? result.sorted { $0.start < $1.start } : result
        }
    }

    /// 素材全体を場面に分ける。数が maxCount ほどに収まるように、素材が長いほど 1 場面を長くする
    static func scenes(in snapshot: ProjectSnapshot, maxCount: Int = 120) -> [AutoEditScene] {
        let total = snapshot.clips.reduce(0) { $0 + ($1.isStill ? 0 : $1.trimmedDuration) }
        let step = max(4, total / Double(max(1, maxCount)))
        let lines = lines(in: snapshot)
        var result: [AutoEditScene] = []
        for (index, clip) in snapshot.clips.enumerated() where clip.trimmedDuration > 0.05 {
            let parts = clip.isStill ? [(start: clip.startTime, end: clip.endTime)]
                                     : split(from: clip.startTime, to: clip.endTime, lines: lines[index], step: step)
            for part in parts {
                result.append(AutoEditScene(clipIndex: index, clipID: clip.id, start: part.start, end: part.end,
                                            text: words(lines[index], from: part.start, to: part.end)))
            }
        }
        return result
    }

    /// from〜to を step 秒ほどずつに分ける。分け目は、近くに話の切れ目(文と文の間)があればそこにする
    static func split(from: Double, to: Double, lines: [Line], step: Double) -> [(start: Double, end: Double)] {
        guard to > from else { return [] }
        guard step > 0.1 else { return [(from, to)] }
        var gaps: [Double] = []
        for (i, line) in lines.enumerated() {
            let next = i + 1 < lines.count ? lines[i + 1].start : line.end + 0.2
            gaps.append(next > line.end ? (line.end + next) / 2 : line.end)
        }
        var result: [(start: Double, end: Double)] = []
        var cursor = from
        while to - cursor > step * 1.5 {
            let wanted = cursor + step
            let near = gaps.filter { $0 > cursor + step * 0.5 && $0 < cursor + step * 1.5 }
                .min { abs($0 - wanted) < abs($1 - wanted) }
            let cut = near ?? wanted
            result.append((cursor, cut))
            cursor = cut
        }
        result.append((cursor, to))
        return result
    }

    /// from〜to で話している言葉(半分以上がこの中にある行だけ)
    static func words(_ lines: [Line], from: Double, to: Double) -> String {
        lines.filter { line in
            let inside = min(to, line.end) - max(from, line.start)
            return inside > 0 && inside >= min(line.end - line.start, to - from) * 0.5
        }.map(\.text).joined(separator: " ")
    }

    /// 隣り合う・重なる区間を 1 つにまとめる(クリップごと・始まりの順)
    static func merged(_ keeps: [AutoEditShotHint]) -> [AutoEditShotHint] {
        var order: [UUID] = []
        var byClip: [UUID: [AutoEditShotHint]] = [:]
        for keep in keeps where keep.end > keep.start {
            if byClip[keep.clipID] == nil { order.append(keep.clipID) }
            byClip[keep.clipID, default: []].append(keep)
        }
        var result: [AutoEditShotHint] = []
        for id in order {
            var list: [AutoEditShotHint] = []
            for keep in (byClip[id] ?? []).sorted(by: { $0.start < $1.start }) {
                if let last = list.last, keep.start <= last.end + 0.05 {
                    list[list.count - 1].end = max(last.end, keep.end)
                } else {
                    list.append(keep)
                }
            }
            result.append(contentsOf: list)
        }
        return result
    }

    /// 元の作品の区間 keeps が、組み立てたあとの作品 built のどこ(出力の秒)に出ているか
    static func outputRanges(of keeps: [AutoEditShotHint], originals: [Clip],
                             in built: ProjectSnapshot) -> [(start: Double, end: Double)] {
        let layout = CompositionBuilder.timelineLayout(for: built)
        var result: [(start: Double, end: Double)] = []
        for keep in keeps {
            guard let source = originals.first(where: { $0.id == keep.clipID }) else { continue }
            let key = ClipOrigin.key(source)
            for (index, clip) in built.clips.enumerated() where index < layout.count && ClipOrigin.key(clip) == key {
                if clip.isStill {
                    result.append((layout[index].start, layout[index].end))
                    continue
                }
                let from = max(keep.start, clip.startTime)
                let to = min(keep.end, clip.endTime)
                guard to > from else { continue }
                let shown = clip.shownOutputRange(from: from, to: to)
                result.append((layout[index].start + shown.start, layout[index].start + shown.end))
            }
        }
        return result
    }
}

/// できあがりのクリップが、元の作品のどのクリップから来たか(分けた切れ端は id が変わるので、ファイルと使っている範囲で見る)
enum ClipOrigin {
    static func key(_ clip: Clip) -> String {
        (clip.stillImageURL ?? clip.url).standardizedFileURL.path
    }

    static func index(of clip: Clip, in originals: [Clip]) -> Int? {
        if let same = originals.firstIndex(where: { $0.id == clip.id && key($0) == key(clip) }) { return same }
        let wanted = key(clip)
        var best: (index: Int, overlap: Double)? = nil
        for (index, original) in originals.enumerated() where key(original) == wanted {
            let overlap = min(original.endTime, clip.endTime) - max(original.startTime, clip.startTime)
            if best == nil || overlap > (best?.overlap ?? 0) { best = (index, overlap) }
        }
        return best?.index
    }

    /// いまのクリップを 1 つずつ、元のどのクリップから来たかに割り当てる。
    /// 同じ素材を 2 回使っているときは、まだ埋まっていないほうに当てる(片方がカットされたのがわかるように)
    static func assign(_ current: [Clip], to originals: [Clip]) -> [Int?] {
        var result = [Int?](repeating: nil, count: current.count)
        var used = [[(start: Double, end: Double)]](repeating: [], count: originals.count)
        for (i, clip) in current.enumerated() {
            guard let same = originals.firstIndex(where: { $0.id == clip.id && key($0) == key(clip) }) else { continue }
            result[i] = same
            used[same].append((clip.startTime, clip.endTime))
        }
        for (i, clip) in current.enumerated() where result[i] == nil {
            let wanted = key(clip)
            var best: (index: Int, free: Double)? = nil
            for (index, original) in originals.enumerated() where key(original) == wanted {
                var free = 0.0
                if original.isStill {
                    free = used[index].isEmpty ? 1 : 0
                } else {
                    let from = max(original.startTime, clip.startTime)
                    let to = min(original.endTime, clip.endTime)
                    if to > from {
                        free = EditorProject.subtracting(used[index], from: [(from, to)], minimumLength: 0)
                            .reduce(0) { $0 + ($1.end - $1.start) }
                    }
                }
                if best == nil || free > (best?.free ?? 0) + 0.01 { best = (index, free) }
            }
            guard let best else { continue }
            let index = best.free > 0.01 ? best.index : (Self.index(of: clip, in: originals) ?? best.index)
            result[i] = index
            used[index].append((clip.startTime, clip.endTime))
        }
        return result
    }
}

/// 場面を、いまの並びのどこに入れるか
enum ScenePlacement {
    struct Item: Equatable {
        /// 元の作品のクリップの番号と、元素材上の始まり
        var clip: Int
        var start: Double
        /// 元素材上の終わり(分かるときだけ)
        var end: Double? = nil
    }

    private static func before(_ a: Item, _ b: Item) -> Bool { a.clip != b.clip ? a.clip < b.clip : a.start < b.start }

    /// いまの並びを、元の作品 originals のどこから来たかで表す
    static func items(_ clips: [Clip], originals: [Clip]) -> [Item?] {
        zip(clips, ClipOrigin.assign(clips, to: originals)).map { clip, origin in
            // 逆再生のクリップは、元素材の後ろの方から先に映る
            origin.map {
                originals[$0].showsReversed ? Item(clip: $0, start: -clip.endTime, end: -clip.startTime)
                    : Item(clip: $0, start: clip.startTime, end: clip.endTime)
            }
        }
    }

    /// いちばんの見どころを頭に出しているか(先頭の場面が、撮った順では次の場面より後ろ)
    static func opensWithHighlight(_ items: [Item?]) -> Bool {
        let marks = items.compactMap { $0 }
        guard marks.count > 2, let first = items.first, let opening = first else { return false }
        return before(marks[1], opening)
    }

    /// 終わりに、いちばんの技と、そのスローをもう一度見せているとき(スケボー・スノボ)の、いちばんの技の番号。
    /// スローのあとには、多くて 1 場面だけ続く
    static func finale(_ items: [Item?]) -> Int? {
        for i in items.indices.dropFirst().suffix(2).reversed() {
            guard let best = items[i - 1], let again = items[i], best.clip == again.clip, let end = best.end,
                  again.start >= best.start - 0.5, again.start < end - 0.2 else { continue }
            return i - 1
        }
        return nil
    }

    /// 撮った順で前にある切れ端のすぐ後ろ(無ければ、後ろにある切れ端のすぐ前)。
    /// いちばんの見どころを頭に出しているときは、その 1 つを目印にしない。終わりのいちばんの技より後ろにも入れない
    static func insertionIndex(_ items: [Item?], clip: Int, start: Double) -> Int {
        let target = Item(clip: clip, start: start)
        var marks = items.enumerated().compactMap { index, item in item.map { (index: index, item: $0) } }
        if opensWithHighlight(items) { marks.removeFirst() }
        let last = finale(items)
        if let last {
            // いちばんの技からそのまま続く所は、そのすぐ後ろ
            if let best = items[last], best.clip == clip, let end = best.end, abs(start - end) < 0.1 { return last + 1 }
            marks.removeAll { $0.index >= last }
        }
        if let previous = marks.filter({ before($0.item, target) }).max(by: { before($0.item, $1.item) }),
           previous.item.clip == clip || !marks.contains(where: { $0.item.clip == clip }) {
            return previous.index + 1
        }
        if let next = marks.filter({ !before($0.item, target) }).min(by: { before($0.item, $1.item) }) {
            return next.index
        }
        return last ?? items.count
    }

    /// a の終わりから b の頭へ、撮ったままひと続きか
    private static func runsOn(_ a: Clip, into b: Clip) -> Bool {
        guard ClipOrigin.key(a) == ClipOrigin.key(b), !a.isStill, a.showsReversed == b.showsReversed else { return false }
        return abs(a.showsReversed ? a.startTime - b.endTime : b.startTime - a.endTime) < 0.08
    }

    /// つなぎの効果 clips[index - 1].transition のある所に場面 added を入れたあとの、前の場面と、入れた場面の効果。
    /// 効果は、素材の変わる所に残す。ひと続きの撮影の途中には残さない
    static func effects(in clips: [Clip], adding added: Clip, at index: Int) -> (previous: ClipTransition, added: ClipTransition) {
        let none = ClipTransition()
        guard clips.indices.contains(index - 1) else { return (none, none) }
        let previous = clips[index - 1], effect = previous.transition
        guard clips.indices.contains(index) else { return runsOn(previous, into: added) ? (none, effect) : (effect, none) }
        let next = clips[index]
        let joins = Array(clips.indices.dropLast())
        // どのつなぎ目にも付けてある動画なら、増えたつなぎ目にも(ひと続きの所のほかは)付ける
        if joins.count > 1, joins.allSatisfy({ clips[$0].transition.isActive }) {
            return (runsOn(previous, into: added) ? none : effect, runsOn(added, into: next) ? none : effect)
        }
        if runsOn(previous, into: added) { return (none, runsOn(added, into: next) ? none : effect) }
        if runsOn(added, into: next) { return (effect, none) }
        let key = ClipOrigin.key(added)
        let staysBefore = ClipOrigin.key(previous) == key, staysAfter = ClipOrigin.key(next) == key
        if staysBefore != staysAfter { return staysBefore ? (none, effect) : (effect, none) }
        // 前とも後ろとも違う素材: 素材が変わるたびに効果を付けてある動画なら、後ろにも付ける
        let changes = joins.filter { ClipOrigin.key(clips[$0]) != ClipOrigin.key(clips[$0 + 1]) }
        let isEverywhere = !staysAfter && changes.allSatisfy { clips[$0].transition.isActive }
            && (changes.count > 1 || effect.type == .dissolve)
        return (effect, isEverywhere ? effect : none)
    }
}
