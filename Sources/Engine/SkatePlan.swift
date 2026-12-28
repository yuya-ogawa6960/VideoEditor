import Foundation

// =====================================================================
// SkatePlan.swift — スケボーの練習の動画を、どの順に、どこからどこまで見せるかを決める
//
// 強い失敗で始め、足元や走りの短い場面をはさみながら、挑戦を撮った順に見せ、いちばんの技を最後に切らずに見せる。
// 決まったと言い切れるときだけ、スローでもう一度見せる。
//
// 守る順番: 1) 技を途中で切らない 2) 頼まれた長さ 3) 曲の拍(カットと着地を拍の上に置く)。
// 拍に合わせるときは、技の前後を長めに残す向きにだけ動かす。
// 時刻は、とくに書いていなければ元素材の秒。
// =====================================================================

enum SkatePlan {
    enum Role: String {
        /// 冒頭の、音の強い場面
        case opening
        /// 足元・走り・仲間などの短い場面
        case detail
        /// 挑戦
        case attempt
        /// いちばんの技
        case best
        /// いちばんの技を、スローでもう一度
        case replay
        /// 決まった技が無いときの、終わりの場面
        case closing
    }

    struct Scene: Equatable {
        var start: Double
        var end: Double
        var score: Double
    }

    /// 頼まれた長さに足りないときだけ使う場面の点数(これより低い点の場面も同じ)
    static let spare = 0.08

    /// 素材 1 つ
    struct Source {
        /// クリップの番号
        var clip: Int
        /// 使える範囲
        var start: Double
        var end: Double
        /// クリップの速さ(1 = 等速)
        var speed = 1.0
        var tries: [SkateSound.Try] = []
        /// 見どころ(短い場面に使う)
        var scenes: [Scene] = []
        /// スローにできるか(逆再生・速さを途中で変えたクリップは不可)
        var canSlow = true
        /// 1 秒のコマ数
        var frameRate = 30.0
    }

    /// 作りたい形
    struct Wish {
        /// できあがりの長さ(秒)
        var length: Double
        /// 頼まれた長さか。true なら、足りないときにほかの場面も足して、ちょうどにする
        var isExact = false
        /// テンポ(1 = ふつう。小さいほど速い)
        var tempo = 1.0
        /// 曲の 1 拍の長さと、最初の拍の位置(できあがりの秒)
        var period = 0.5
        var origin = 0.0
        /// 決まったと言い切れない技も、スローでもう一度見せるか(雪の上では、音で確かめられない)
        var likesSlow = false
        /// いちばんの技・冒頭に使うクリップ(頼まれたとき)
        var bestClip: Int?
        var openingClip: Int?
    }

    /// 見せる場面 1 つ
    struct Shot: Equatable {
        var clip: Int
        var start: Double
        var end: Double
        /// クリップの速さに掛ける速さ(0.5 = 半分)
        var slow = 1.0
        var role: Role
        /// 着地
        var landing: Double?
    }

    // MARK: - 並べる

    /// 技が 1 つも見つからなければ空
    static func shots(from sources: [Source], wish: Wish) -> [Shot] {
        let maker = Maker(sources: sources, wish: wish)
        return maker.make()
    }

    /// できあがりの長さ(秒)
    static func length(of shots: [Shot], sources: [Source]) -> Double {
        shots.reduce(0) { $0 + output(of: $1, sources: sources) }
    }

    static func output(of shot: Shot, sources: [Source]) -> Double {
        let speed = sources.first { $0.clip == shot.clip }?.speed ?? 1
        return max(0, shot.end - shot.start) / max(0.05, speed * shot.slow)
    }

    /// スローの速さ。コマの少ない動画をゆっくりにすると、カクカクするので、かけない
    static func slow(frameRate: Double) -> Double? {
        if frameRate >= 100 { return 0.35 }
        if frameRate >= 45 { return 0.5 }
        return frameRate >= 28 ? 0.7 : nil
    }

    /// テンポがこれより速いときは、半拍でも切り、板を弾く前も短くする
    static let brisk = 0.95

    /// 曲の拍を、カットに使いやすい長さ(0.34〜0.68 秒)にそろえる
    static func beat(_ period: Double) -> Double {
        guard period.isFinite, period > 0.05 else { return 0.5 }
        var value = period
        while value < 0.34 { value *= 2 }
        while value >= 0.68 { value /= 2 }
        return value
    }

    // MARK: - 中身

    /// 1 回の挑戦(素材の番号つき)
    private struct Unit {
        var source: Int
        var item: SkateSound.Try
        /// ほかの挑戦にかからない範囲
        var lower: Double
        var upper: Double
        /// 撮った順
        var order: Int
    }

    /// 短い場面
    private struct Detail: Equatable {
        var source: Int
        var start: Double
        var end: Double
        var score: Double
    }

    /// 並べる前の部品
    private enum Part {
        case unit(Unit, Role)
        case detail(Detail, Role)
        case replay(Unit)
    }

    private struct Maker {
        let sources: [Source]
        let wish: Wish
        let period: Double
        let origin: Double

        init(sources: [Source], wish: Wish) {
            self.sources = sources
            self.wish = wish
            period = SkatePlan.beat(wish.period) * (wish.tempo < SkatePlan.brisk ? 0.5 : 1)
            let shift = wish.origin.isFinite ? wish.origin.truncatingRemainder(dividingBy: period) : 0
            origin = shift < 0 ? shift + period : shift
        }

        private var goal: Double { max(2, wish.length) }

        func make() -> [Shot] {
            let units = self.units()
            guard !units.isEmpty else { return [] }
            let best = self.best(of: units)
            var others = units.filter { $0.order != best.order }
            var opening: Unit?
            if goal >= 12, others.count >= 2 || (others.count == 1 && wish.openingClip != nil) {
                opening = self.opening(of: others)
                others.removeAll { $0.order == opening?.order }
            }
            let ranked = self.ranked(others)
            let all = self.details(around: units)
            let details = all.filter { $0.score > SkatePlan.spare }
            let hasReplay = goal >= 14 && canReplay(best)

            // 入るだけの挑戦と、その 9 割ほどの数の短い場面
            func parts(_ tries: [Unit], _ shorts: Int, replay: Bool, opens: Bool) -> [Part] {
                arrange(tries: tries.sorted { $0.order < $1.order }, details: details, count: shorts,
                        opening: opens ? opening : nil, best: best, replay: replay)
            }
            func seconds(_ list: [Part]) -> Double { length(of: placed(list)) }

            var picked = ranked
            var chosen: [Part] = []
            var shorts = 0
            while true {
                shorts = min(details.count, picked.isEmpty ? 2 : max(1, Int((Double(picked.count) * 0.9).rounded())))
                chosen = parts(picked, shorts, replay: hasReplay, opens: true)
                if seconds(chosen) <= goal + 0.01 || picked.isEmpty { break }
                picked.removeLast()
            }
            let rest = Array(ranked.dropFirst(picked.count))
            var replays = hasReplay
            var opens = true
            // 短い動画では、短い場面・冒頭・スローの順に外す
            while seconds(chosen) > goal + 0.01, shorts > 0 {
                shorts -= 1
                chosen = parts(picked, shorts, replay: replays, opens: opens)
            }
            if seconds(chosen) > goal + 0.01, opening != nil {
                opens = false
                chosen = parts(picked, shorts, replay: replays, opens: opens)
            }
            if seconds(chosen) > goal + 0.01, replays {
                replays = false
                chosen = parts(picked, shorts, replay: replays, opens: opens)
            }
            // 入りきらなかった挑戦のうち、余った長さに入るものを足す
            for unit in rest {
                let wider = parts(picked + [unit], shorts, replay: replays, opens: opens)
                guard seconds(wider) <= goal + 0.01 else { continue }
                picked.append(unit)
                chosen = wider
            }
            // まだ余っていれば、短い場面も足す(挑戦の 2 倍 + 4 まで)
            while shorts < min(details.count, 2 * picked.count + 4) {
                let wider = parts(picked, shorts + 1, replay: replays, opens: opens)
                guard seconds(wider) <= goal + 0.01 else { break }
                shorts += 1
                chosen = wider
            }
            return finished(chosen, leftovers: all)
        }

        // MARK: 選ぶ

        private func units() -> [Unit] {
            var list: [Unit] = []
            for (s, source) in sources.enumerated() {
                let tries = source.tries.filter { $0.pop >= source.start - 0.05 && $0.landing <= source.end + 0.05 }
                    .sorted { $0.pop < $1.pop }
                for (i, item) in tries.enumerated() {
                    let lower = i > 0 ? max(source.start, min(item.pop - 0.1, tries[i - 1].landing + 0.25)) : source.start
                    let upper = i + 1 < tries.count ? min(source.end, max(item.landing + 0.1, tries[i + 1].pop - 0.2)) : source.end
                    list.append(Unit(source: s, item: item, lower: lower, upper: upper, order: list.count))
                }
            }
            return list
        }

        /// 最後に見せる技。決まったものが先。長く宙にいた・音の強い・あとで撮ったものほど上
        private func best(of units: [Unit]) -> Unit {
            var pool = units
            if let clip = wish.bestClip {
                let asked = units.filter { sources[$0.source].clip == clip }
                if !asked.isEmpty { pool = asked }
            }
            func value(_ unit: Unit) -> Double {
                let item = unit.item
                let air = item.landing - (item.lastPop ?? item.pop)
                var value = item.made * 2 + item.score
                value += item.isRough ? 0.2 : 0.5 * min(1, max(0, (air - 0.2) / 0.5))
                if item.isLast { value += 0.15 }
                if item.lastPop != nil { value += 0.4 }
                if units.count > 1 { value += 0.25 * Double(unit.order) / Double(units.count - 1) }
                // 前後が短く切れている技は、見せ場に向かない
                if item.pop - unit.lower < 0.5 { value -= 0.3 }
                if unit.upper - item.landing < 0.6 { value -= 0.4 }
                return value
            }
            return pool.max { value($0) < value($1) } ?? units[0]
        }

        /// 冒頭に見せる場面: 音の強い失敗。無ければ、いちばん音のはっきりした挑戦
        private func opening(of units: [Unit]) -> Unit? {
            var pool = units
            if let clip = wish.openingClip {
                let asked = units.filter { sources[$0.source].clip == clip }
                if !asked.isEmpty { pool = asked }
            }
            return pool.max { $0.item.score + ($0.item.isMissed ? 0.5 : 0) < $1.item.score + ($1.item.isMissed ? 0.5 : 0) }
        }

        /// 使う順(どのクリップも 1 回ずつ、その中ではっきりした技から)
        private func ranked(_ units: [Unit]) -> [Unit] {
            var turns: [Int: Int] = [:]
            func worth(_ unit: Unit) -> Double { unit.item.score + abs(unit.item.made - 0.5) * 0.3 }
            let sorted = units.sorted { worth($0) != worth($1) ? worth($0) > worth($1) : $0.order < $1.order }
            var numbered: [(turn: Int, unit: Unit)] = []
            for unit in sorted {
                let turn = turns[unit.source, default: 0]
                turns[unit.source] = turn + 1
                numbered.append((turn, unit))
            }
            return numbered.enumerated().sorted { a, b in
                a.element.turn != b.element.turn ? a.element.turn < b.element.turn : a.offset < b.offset
            }.map(\.element.unit)
        }

        private func canReplay(_ best: Unit) -> Bool {
            let source = sources[best.source]
            guard source.canSlow, source.speed > 0.9, SkatePlan.slow(frameRate: source.frameRate * source.speed) != nil else { return false }
            // 転んだと分かっているときは見せない。決まったか分からないときは、大きくはっきり写っているときだけ
            return best.item.made >= 0.6 ? best.item.score >= 0.4 : best.item.made >= 0.45 && best.item.score >= (wish.likesSlow ? 0.35 : 0.6)
        }

        /// 挑戦にかからない、短い場面に使える所(点数の高い順。クリップが偏らないように 1 つずつ)
        private func details(around units: [Unit]) -> [Detail] {
            var list: [Detail] = []
            for (s, source) in sources.enumerated() {
                let taken = units.filter { $0.source == s }.map { unit -> (Double, Double) in
                    let item = unit.item
                    guard let from = item.seenFrom, let to = item.seenTo else { return (item.pop - 2.2, item.landing + 1.9) }
                    return (min(item.pop - 1, from - 0.45), max(item.landing + 0.9, to + 0.45))
                }
                var scenes = source.scenes.sorted { $0.score > $1.score }
                // 見どころが無い所からも、足りないときのために拾えるようにする
                scenes.append(Scene(start: source.start, end: source.end, score: 0.25 * SkatePlan.spare))
                var used = taken
                for scene in scenes {
                    for free in Self.free(from: max(source.start, scene.start), to: min(source.end, scene.end), without: used)
                    where free.1 - free.0 >= (scene.score > SkatePlan.spare ? 0.6 : 1) * source.speed {
                        // 長い所は、3 秒ごとに 1 つ
                        let count = max(1, Int(((free.1 - free.0) / 3).rounded()))
                        let each = (free.1 - free.0) / Double(count)
                        for k in 0..<count {
                            let start = free.0 + Double(k) * each
                            list.append(Detail(source: s, start: start, end: start + each, score: scene.score - 0.02 * Double(k)))
                        }
                        used.append(free)
                    }
                }
            }
            var turns: [Int: Int] = [:]
            let sorted = list.enumerated().sorted { a, b in
                a.element.score != b.element.score ? a.element.score > b.element.score : a.offset < b.offset
            }.map(\.element)
            var numbered: [(turn: Int, detail: Detail)] = []
            for detail in sorted {
                let turn = turns[detail.source, default: 0]
                turns[detail.source] = turn + 1
                // 足りないときだけ使う場面は、いつも後ろ
                numbered.append((detail.score > SkatePlan.spare ? turn : turn + 100_000, detail))
            }
            return numbered.enumerated().sorted { a, b in
                a.element.turn != b.element.turn ? a.element.turn < b.element.turn : a.offset < b.offset
            }.map(\.element.detail)
        }

        /// from〜to から、使った所を除いた残り
        static func free(from: Double, to: Double, without used: [(Double, Double)]) -> [(Double, Double)] {
            guard to > from else { return [] }
            var result: [(Double, Double)] = []
            var cursor = from
            for range in used.sorted(by: { $0.0 < $1.0 }) where range.1 > from && range.0 < to {
                if range.0 > cursor { result.append((cursor, min(range.0, to))) }
                cursor = max(cursor, range.1)
            }
            if cursor < to { result.append((cursor, to)) }
            return result
        }

        // MARK: 並べる

        /// 冒頭 → 短い場面のまとまりと、挑戦 2〜3 回を交互に → いちばんの技 → スロー(決まった技が無ければ、短い場面で終わる)
        private func arrange(tries: [Unit], details: [Detail], count: Int, opening: Unit?, best: Unit, replay: Bool) -> [Part] {
            var picked = Array(details.prefix(count)).sorted { $0.source != $1.source ? $0.source < $1.source : $0.start < $1.start }
            var closing: Detail?
            if !best.item.isMade, !replay, picked.count >= 2 {
                // できれば、いちばんの技よりあとに撮った場面で終わる
                let index = picked.lastIndex { $0.source > best.source || ($0.source == best.source && $0.start > best.item.landing) }
                closing = picked.remove(at: index ?? picked.count - 1)
            }
            // 短い場面は 2〜3 個ずつまとめる
            let groups = picked.isEmpty ? 0 : min(tries.count + 1, Int((Double(picked.count) / 2.5).rounded(.up)))
            var sizes: [Int: Int] = [:]
            if groups > 0 {
                for k in 0..<groups {
                    let place = Int((Double(k) * Double(tries.count) / Double(groups)).rounded())
                    sizes[place, default: 0] += picked.count / groups + (k < picked.count % groups ? 1 : 0)
                }
            }
            var parts: [Part] = []
            if let opening { parts.append(.unit(opening, .opening)) }
            var previous = opening?.source
            for place in 0...tries.count {
                let next = place < tries.count ? tries[place].source : best.source
                let size = sizes[place] ?? 0
                for k in 0..<size where !picked.isEmpty {
                    // となりと同じクリップが続かないように選ぶ(同じ画が少しだけ飛ぶのを避ける)
                    let isLast = k == size - 1
                    let index = picked.firstIndex { $0.source != previous && (!isLast || $0.source != next) }
                        ?? picked.firstIndex { $0.source != previous } ?? 0
                    let detail = picked.remove(at: index)
                    parts.append(.detail(detail, .detail))
                    previous = detail.source
                }
                guard place < tries.count else { continue }
                parts.append(.unit(tries[place], .attempt))
                previous = tries[place].source
            }
            parts.append(.unit(best, .best))
            if replay { parts.append(.replay(best)) }
            if let closing { parts.append(.detail(closing, .closing)) }
            return parts
        }

        // MARK: 長さ

        /// この時刻かそのあとの、いちばん近い拍
        private func beat(atOrAfter time: Double) -> Double {
            origin + max(0, ((time - origin) / period - 0.02).rounded(.up)) * period
        }

        private func beat(atOrBefore time: Double) -> Double? {
            let index = ((time - origin) / period + 0.02).rounded(.down)
            return index < 0 ? nil : origin + index * period
        }

        private func beat(near time: Double) -> Double { origin + max(0, ((time - origin) / period).rounded()) * period }

        /// 技の前後に残す長さ(できあがりの秒)
        private func margins(_ unit: Unit, _ role: Role) -> (beforePop: Double, beforeLanding: Double, after: Double) {
            let wide = comfortable(unit, role)
            guard let seen = self.seen(unit) else { return wide }
            // 人がまだいない・もういない所は、のばして見せない
            let head = max(0.15, seen.before - seen.trick + min(0.35, seen.lead))
            let tail = max(0.3, seen.after + min(0.3, seen.tail))
            var before = wide.beforePop
            var after = max(wide.after, 0.8)
            // 弾く所と着地がおおよそのときは、動きの始まりから、おさまる所まで
            let speed = max(0.05, sources[unit.source].speed)
            if let from = unit.item.movesFrom { before = max(before, min(0.8, (unit.item.pop - from) / speed + 0.05)) }
            if let to = unit.item.movesTo { after = max(after, min(1.2, (to - unit.item.landing) / speed + 0.05)) }
            return (min(before, head), min(wide.beforeLanding, seen.trick + head), min(after, tail))
        }

        /// 滑っている人が見えている長さ(できあがりの秒。着地の前と後ろ)。lead・tail: その外側で、はっきり写っている長さ
        private func seen(_ unit: Unit) -> (before: Double, after: Double, trick: Double, lead: Double, tail: Double)? {
            guard let from = unit.item.seenFrom, let to = unit.item.seenTo else { return nil }
            let speed = max(0.05, sources[unit.source].speed)
            return ((unit.item.landing - from) / speed, (to - unit.item.landing) / speed, (unit.item.landing - unit.item.pop) / speed,
                    unit.item.clearBefore / speed, unit.item.clearAfter / speed)
        }

        private func comfortable(_ unit: Unit, _ role: Role) -> (beforePop: Double, beforeLanding: Double, after: Double) {
            let tempo = min(1.6, max(0.6, wish.tempo))
            let item = unit.item
            switch role {
            case .opening:
                return (0.25, 0.7, 0.6)
            case .best:
                let calm = min(1.2, max(0.85, tempo))
                return item.isMissed ? (0.6, 1.6, 2.2) : (1.0, 2.4 * calm, 1.5 * calm)
            default:
                if item.isMissed { return (0.35, 0.95 * tempo, max(0.45, 0.6 * tempo)) }
                return (wish.tempo < SkatePlan.brisk ? 0.35 : 0.6, 1.5 * tempo, max(0.6, 0.9 * tempo))
            }
        }

        /// 部品ごとの、使ってよい範囲(素材の秒)。となりの部品と、同じ所を使わないようにする
        private func bounds(of parts: [Part]) -> [Int: (lower: Double, upper: Double)] {
            struct Place {
                var index: Int
                var from: Double
                var to: Double
                var unit: Unit?
            }
            var places: [Int: [Place]] = [:]
            for (index, part) in parts.enumerated() {
                switch part {
                case let .unit(unit, _):
                    places[unit.source, default: []].append(Place(index: index, from: unit.item.pop, to: unit.item.landing, unit: unit))
                case let .detail(detail, _):
                    places[detail.source, default: []].append(Place(index: index, from: detail.start, to: detail.end))
                case .replay:
                    break
                }
            }
            func border(_ a: Place, _ b: Place) -> Double {
                guard let first = a.unit?.item else { return a.to }
                guard let second = b.unit?.item else { return b.from }
                var middle = a.to + 0.4 * (b.from - a.to)
                if let left = first.seenTo, let right = second.seenFrom, left < right { middle = (left + right) / 2 }
                return min(b.from - 0.1, max(a.to + 0.1, middle))
            }
            var result: [Int: (lower: Double, upper: Double)] = [:]
            for list in places.values {
                let sorted = list.sorted { $0.from < $1.from }
                for (k, place) in sorted.enumerated() {
                    var lower = place.unit?.lower ?? place.from
                    var upper = place.unit?.upper ?? place.to
                    if k > 0 { lower = max(lower, border(sorted[k - 1], place)) }
                    if k + 1 < sorted.count { upper = min(upper, border(place, sorted[k + 1])) }
                    result[place.index] = (min(lower, place.from), max(upper, place.to))
                }
            }
            return result
        }

        /// 並べた部品を、拍に合わせて場面にする。extra: 場面ごとに、足す拍の数。
        /// isLoose: ほかに足す所が無いとき。人が見えていない所までのばしてよい
        private func placed(_ parts: [Part], extra: [Int: Int] = [:], isLoose: Bool = false) -> [Shot] {
            let bounds = self.bounds(of: parts)
            var shots: [Shot] = []
            var cursor = 0.0
            for (index, part) in parts.enumerated() {
                let more = Double(extra[index] ?? 0) * period
                let shot: Shot
                switch part {
                case .unit(var unit, let role):
                    if let range = bounds[index] {
                        unit.lower = range.lower
                        unit.upper = range.upper
                    }
                    shot = place(unit, role, at: cursor, more: more, isLoose: isLoose)
                case let .replay(unit):
                    shot = place(replayOf: unit, at: cursor, more: more)
                case let .detail(detail, role):
                    shot = place(detail, role, at: cursor, more: more)
                }
                guard shot.end - shot.start > 0.05 else { continue }
                shots.append(shot)
                cursor += SkatePlan.output(of: shot, sources: sources)
            }
            return shots
        }

        private func length(of shots: [Shot]) -> Double { SkatePlan.length(of: shots, sources: sources) }

        private func place(_ unit: Unit, _ role: Role, at cursor: Double, more: Double, isLoose: Bool) -> Shot {
            let speed = max(0.05, sources[unit.source].speed)
            let item = unit.item
            let needs = margins(unit, role)
            let trick = (item.landing - item.pop) / speed
            // 着地を拍の上に置く。前が足りなければ、弾く所が入る範囲で 1 拍ずつ短くする
            let wanted = max(trick + needs.beforePop, needs.beforeLanding) + more * 0.5
            var room = max(0, (item.landing - unit.lower) / speed)
            var space = max(0, (unit.upper - item.landing) / speed)
            let seen = self.seen(unit)
            if let seen, !isLoose {
                room = max(trick + 0.12, min(room, seen.before + min(0.8, seen.lead + 0.1)))
                space = min(space, max(0.4, seen.after + min(0.8, seen.tail + 0.1)))
            }
            var before = beat(atOrAfter: cursor + wanted) - cursor
            // 長めにすると人のいない所まで入るときは、近い方の拍にする
            if let seen, before > seen.before + min(0.35, seen.lead + 0.1), beat(near: cursor + wanted) - cursor >= trick + 0.2 {
                before = beat(near: cursor + wanted) - cursor
            }
            if before > room {
                if let earlier = beat(atOrBefore: cursor + room), earlier - cursor >= trick + 0.12 {
                    before = earlier - cursor
                } else {
                    before = room
                }
            }
            let landing = cursor + before
            var after = beat(atOrAfter: landing + needs.after + more * 0.5) - landing
            if let seen, after > seen.after + min(0.3, seen.tail + 0.1), beat(near: landing + needs.after + more * 0.5) - landing >= 0.6 {
                after = beat(near: landing + needs.after + more * 0.5) - landing
            }
            if after > space {
                if let earlier = beat(atOrBefore: landing + space), earlier - landing >= min(seen == nil ? 0.4 : 0.6, needs.after) {
                    after = earlier - landing
                } else {
                    // カメラが振られて、だれもいなくなる所までは入れない
                    after = seen == nil ? space : min(space, needs.after)
                }
            }
            return Shot(clip: sources[unit.source].clip, start: item.landing - before * speed, end: item.landing + after * speed,
                        role: role, landing: item.landing)
        }

        /// スロー: 最後の技だけを、弾く少し前から着地の少しあとまで
        private func place(replayOf unit: Unit, at cursor: Double, more: Double) -> Shot {
            let source = sources[unit.source]
            let slow = SkatePlan.slow(frameRate: source.frameRate * source.speed) ?? 1
            let rate = max(0.05, source.speed * slow)
            let item = unit.item
            let pop = item.lastPop ?? item.pop
            var start = max(unit.lower, pop - 0.35 * source.speed)
            var end = item.landing + 0.35 * source.speed
            if item.isRough {
                // 弾く所と着地がおおよそなので、広めに。本当の着地は、動きのまん中よりずっとあとのことが多い
                let middle = (pop + item.landing) / 2
                start = max(unit.lower, middle - 0.7 * source.speed)
                end = min(unit.upper, middle + 1.2 * source.speed)
            }
            let least = max(0.1, (end - start) / rate)
            let most = max(0.1, (unit.upper - start) / rate)
            var length = beat(atOrAfter: cursor + least + more) - cursor
            if length > most { length = most }
            return Shot(clip: source.clip, start: start, end: start + length * rate, slow: slow, role: .replay, landing: item.landing)
        }

        private func place(_ detail: Detail, _ role: Role, at cursor: Double, more: Double) -> Shot {
            let speed = max(0.05, sources[detail.source].speed)
            let tempo = min(1.6, max(0.6, wish.tempo))
            let wanted = role == .closing ? 1.8 : 0.9 * tempo
            // 近い拍まで(0.5 秒より短くしない)
            let beats = max(1, max((0.5 / period).rounded(.up), (wanted / period).rounded()))
            let room = (detail.end - detail.start) / speed
            var length = beat(atOrAfter: cursor + (beats - 0.5) * period + more) - cursor
            if length > room {
                if let earlier = beat(atOrBefore: cursor + room), earlier - cursor >= 0.45 {
                    length = earlier - cursor
                } else {
                    length = room
                }
            }
            let middle = (detail.start + detail.end) / 2
            let start = min(max(detail.start, middle - length * speed / 2), detail.end - length * speed)
            return Shot(clip: sources[detail.source].clip, start: max(detail.start, start), end: max(detail.start, start) + length * speed,
                        role: role, landing: nil)
        }

        // MARK: 仕上げ

        /// 頼まれた長さなら、足りない分を 1 拍ずつ足して、最後の場面でちょうどにする
        private func finished(_ parts: [Part], leftovers: [Detail]) -> [Shot] {
            var parts = parts
            var extra: [Int: Int] = [:]
            var shots = placed(parts)
            if wish.isExact {
                var stuck = Set<Int>()
                var refused: [Detail] = []
                /// スローを足すと、頼まれた長さを超える挑戦
                var tired = Set<Int>()
                var isLoose = false
                /// 1 拍足しても変わらない場面も、続けて何拍か足してみる
                var isPatient = false
                var round = 0
                while length(of: shots) + period <= goal + 0.01, round < 4_000 {
                    round += 1
                    // 短い場面と挑戦の前後を、先に均等に足す。それでも足りなければ、残りの場面を足す
                    let order = parts.indices.filter { !stuck.contains($0) }.sorted { a, b in
                        let x = Double(extra[a] ?? 0) * weight(parts[a])
                        let y = Double(extra[b] ?? 0) * weight(parts[b])
                        return x != y ? x < y : a < b
                    }
                    if let index = order.first(where: { (extra[$0] ?? 0) < limit(parts[$0], isLoose: isLoose) }) {
                        let present = length(of: shots)
                        var isLonger = false
                        for step in 1...(isPatient ? 3 : 1) {
                            var longer = extra
                            longer[index, default: 0] += step
                            let next = placed(parts, extra: longer, isLoose: isLoose)
                            guard length(of: next) <= goal + 0.01 else { break }
                            if length(of: next) - present >= 0.01 {
                                extra = longer
                                shots = next
                                isLonger = true
                                break
                            }
                        }
                        if !isLonger { stuck.insert(index) }
                        continue
                    }
                    let added = unused(leftovers, in: shots, except: refused)
                    if (added?.score ?? 0) <= SkatePlan.spare, let place = nextReplay(in: parts, except: tired),
                       case let .unit(unit, _) = parts[place] {
                        // だれもいない場面を足す前に、ほかの技もスローでもう一度見せる
                        let wider = inserting(.replay(unit), at: place + 1, into: parts, extra, stuck)
                        let next = placed(wider.parts, extra: wider.extra, isLoose: isLoose)
                        if length(of: next) > goal + 0.01 || next.count <= shots.count {
                            tired.insert(unit.order)
                        } else {
                            (parts, extra, stuck) = wider
                            shots = next
                        }
                    } else if (added?.score ?? 0) <= SkatePlan.spare, !isPatient {
                        // だれもいない場面を足す前に、いまの場面を、人が見えている所までのばす
                        isPatient = true
                        stuck = []
                    } else if let added {
                        // いちばんの技の前に、撮った順のまま足す
                        let place = parts.lastIndex { if case .unit(_, .best) = $0 { return true } else { return false } } ?? parts.count
                        let wider = inserting(.detail(added, .detail), at: place, into: parts, extra, stuck)
                        let next = placed(wider.parts, extra: wider.extra, isLoose: isLoose)
                        if length(of: next) > goal + 0.01 || next.count <= shots.count {
                            refused.append(added)
                        } else {
                            (parts, extra, stuck) = wider
                            shots = next
                        }
                    } else if !isLoose {
                        isLoose = true
                        stuck = []
                    } else {
                        break
                    }
                }
                if length(of: shots) + period <= goal + 0.01 { shots = filled(shots) }
            }
            return fitted(shots)
        }

        /// part を place に入れる(場面ごとに覚えている数と、もうのばせない場面の番号も、ずらす)
        private func inserting(_ part: Part, at place: Int, into parts: [Part], _ extra: [Int: Int],
                               _ stuck: Set<Int>) -> (parts: [Part], extra: [Int: Int], stuck: Set<Int>) {
            var wider = parts
            wider.insert(part, at: place)
            return (wider, Dictionary(uniqueKeysWithValues: extra.map { ($0.key >= place ? $0.key + 1 : $0.key, $0.value) }),
                    Set(stuck.map { $0 >= place ? $0 + 1 : $0 }))
        }

        /// 次に、スローでもう一度見せる挑戦の場所(はっきりした技から。いちばんの技もスローで見せるときだけで、20 秒に 1 回くらいまで)。
        /// いちばんの技のすぐ前の挑戦は、ほかに無いときだけ
        private func nextReplay(in parts: [Part], except refused: Set<Int>) -> Int? {
            var shown = Set<Int>()
            for case let .replay(unit) in parts { shown.insert(unit.order) }
            guard !shown.isEmpty, shown.count < 1 + max(1, Int(goal / 20)) else { return nil }
            var pool: [(place: Int, score: Double, isLast: Bool)] = []
            for (k, part) in parts.enumerated() {
                guard case let .unit(unit, role) = part, role == .attempt, !shown.contains(unit.order), !refused.contains(unit.order),
                      canReplay(unit) else { continue }
                var isLast = false
                if k + 1 < parts.count, case .unit(_, .best) = parts[k + 1] { isLast = true }
                pool.append((k, unit.item.score, isLast))
            }
            let far = pool.filter { !$0.isLast }
            return (far.isEmpty ? pool : far).max { $0.score < $1.score }?.place
        }

        /// 素材とほとんど同じ長さを頼まれたとき: 使っていない所を、となりの場面に足す(拍には合わせない)
        private func filled(_ shots: [Shot]) -> [Shot] {
            var shots = shots
            for _ in 0..<3 {
                let gap = goal - length(of: shots)
                guard gap > 0.02 else { break }
                let rooms = shots.indices.map { room(around: $0, in: shots) }
                let total = rooms.reduce(0) { $0 + $1.before + $1.after }
                guard total > 0.01 else { break }
                let share = min(1, gap / total)
                for (index, room) in rooms.enumerated() {
                    shots[index].start -= room.before * share * room.rate
                    shots[index].end += room.after * share * room.rate
                }
            }
            return shots
        }

        /// この場面の前と後ろにある、まだ使っていない長さ(できあがりの秒。となりの場面との間は半分ずつ)
        private func room(around index: Int, in shots: [Shot]) -> (before: Double, after: Double, rate: Double) {
            let shot = shots[index]
            guard shot.role != .replay, let source = sources.first(where: { $0.clip == shot.clip }) else { return (0, 0, 1) }
            let rate = max(0.05, source.speed * shot.slow)
            var lower = source.start
            var upper = source.end
            // 使わなかった挑戦の途中には入らない
            for item in source.tries {
                if item.landing <= shot.start + 0.01 { lower = max(lower, item.landing + 0.25) }
                if item.pop >= shot.end - 0.01 { upper = min(upper, item.pop - 0.2) }
            }
            // 前の場面か後ろの場面かは、まん中で決める。拍に合わせた場面どうしは、ごくわずかに重なることがあり、
            // 端で決めると、となりがいないことになって、同じ所を 2 回見せていた
            for (k, other) in shots.enumerated() where k != index && other.clip == shot.clip && other.role != .replay {
                if other.start + other.end <= shot.start + shot.end {
                    lower = max(lower, (other.end + shot.start) / 2)
                } else {
                    upper = min(upper, (other.start + shot.end) / 2)
                }
            }
            return (max(0, shot.start - lower) / rate, max(0, upper - shot.end) / rate, rate)
        }

        private func weight(_ part: Part) -> Double {
            switch part {
            case .detail: return 1
            case .unit(_, .best): return 2
            case .unit: return 1.5
            case .replay: return 4
            }
        }

        private func limit(_ part: Part, isLoose: Bool) -> Int {
            // 半拍ずつ足すときは、回数を倍にする
            let share = wish.tempo < SkatePlan.brisk ? 2 : 1
            switch part {
            case let .detail(detail, _): return share * (isLoose ? 6 : detail.score > SkatePlan.spare ? 4 : 2)
            case .unit: return share * 8
            case .replay: return share
            }
        }

        /// まだ使っていない、短い場面
        private func unused(_ details: [Detail], in shots: [Shot], except refused: [Detail]) -> Detail? {
            details.first { detail in
                if refused.contains(detail) { return false }
                let clip = sources[detail.source].clip
                return !shots.contains { $0.clip == clip && $0.start < detail.end - 0.05 && $0.end > detail.start + 0.05 }
            }
        }

        /// 最後の場面の終わりを動かして、長さをちょうどにする(技の途中では切らない)
        private func fitted(_ shots: [Shot]) -> [Shot] {
            var shots = shots
            guard let last = shots.last, let source = sources.first(where: { $0.clip == last.clip }) else { return shots }
            let rate = max(0.05, source.speed * last.slow)
            let gap = goal - length(of: shots)
            guard wish.isExact ? abs(gap) > 0.001 : gap < -0.001 else { return shots }
            let lowest = last.landing.map { $0 + 0.3 * source.speed } ?? last.start + 0.4 * rate
            let highest = upper(of: last, in: source, among: shots)
            shots[shots.count - 1].end = min(highest, max(min(last.end, lowest), last.end + gap * rate))
            let short = goal - length(of: shots)
            guard wish.isExact, short > 0.02 else { return shots }
            // 最後の場面が、素材の終わりまで来ている: 近くの場面から順に、続き(無ければ手前)を見せる
            for index in shots.indices.dropLast().reversed() {
                let room = self.room(around: index, in: shots)
                guard room.after >= short else { continue }
                shots[index].end += short * room.rate
                return shots
            }
            for index in shots.indices.dropLast().reversed() {
                let room = self.room(around: index, in: shots)
                guard room.before >= short else { continue }
                shots[index].start -= short * room.rate
                return shots
            }
            return shots
        }

        /// 最後の場面の終わりを延ばしてよい所(次の挑戦の手前・もう使った所の手前・素材の終わり)
        private func upper(of shot: Shot, in source: Source, among shots: [Shot]) -> Double {
            let next = source.tries.map(\.pop).filter { $0 > shot.end - 0.01 }.min() ?? .infinity
            var limit = min(source.end, next - 0.2)
            if shot.role == .replay {
                // スローは、拍に足りない分だけ
                limit = min(limit, shot.end + 0.7 * source.speed * shot.slow)
            } else {
                let used = shots.filter { $0.clip == shot.clip && $0.role != .replay && $0.start + $0.end > shot.start + shot.end }.map(\.start).min()
                limit = min(limit, used ?? .infinity)
            }
            return max(shot.end, limit)
        }
    }
}
