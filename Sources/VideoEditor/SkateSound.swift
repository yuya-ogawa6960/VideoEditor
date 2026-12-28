import Foundation

// =====================================================================
// SkateSound.swift — スケボーの動画の音から、技の始まりと終わりを探す
//
// 技は「板を弾く音 → 空中(車輪の音が消える) → 着地の音」の順に鳴る。10 ミリ秒ごとの音の大きさだけを見て、
// この並びを探す。決まったか転んだかは、着地のあとも車輪の音が続くか、板のはねる音が続くかで見分ける。
// 分からないときは、分からないまま返す(転んだ所を「決まった技」として見せないため)。
// 時刻は、渡した音の先頭からの秒。計算は端末の中だけで終わる。
// =====================================================================

enum SkateSound {
    static let sampleRate = 16_000.0
    /// 1 マスの長さ(秒)
    static let step = 0.01

    /// 10 ミリ秒ごとの音の大きさ(dB)
    struct Levels {
        /// 高い音ほど強く数えた大きさ(板の音は目立ち、風の音は小さくなる)
        var sharp: [Double] = []
        /// ふつうの大きさ
        var full: [Double] = []
        /// 低い音(ベース・太鼓)だけの大きさ
        var low: [Double] = []

        var duration: Double { Double(sharp.count) * SkateSound.step }
    }

    /// 音を少しずつ受け取って、大きさの列にする
    struct Meter {
        private(set) var levels = Levels()
        private var previous: Float?
        private var sharpSum = 0.0
        private var fullSum = 0.0
        private var lowSum = 0.0
        private var low = (first: 0.0, second: 0.0)
        private var count = 0
        private let frame = Int(SkateSound.sampleRate * SkateSound.step)
        /// 150 Hz より高い音を弱める割合
        private let ease = 1 - exp(-2 * Double.pi * 150 / SkateSound.sampleRate)

        mutating func add(_ chunk: [Float]) {
            for sample in chunk {
                let value = sample.isFinite ? sample : 0
                let change = Double(value - (previous ?? value))
                previous = value
                sharpSum += change * change
                fullSum += Double(value) * Double(value)
                low.first += ease * (Double(value) - low.first)
                low.second += ease * (low.first - low.second)
                lowSum += low.second * low.second
                count += 1
                guard count == frame else { continue }
                levels.sharp.append(10 * log10(sharpSum / Double(frame) + 1e-10))
                levels.full.append(10 * log10(fullSum / Double(frame) + 1e-10))
                levels.low.append(10 * log10(lowSum / Double(frame) + 1e-10))
                sharpSum = 0
                fullSum = 0
                lowSum = 0
                count = 0
            }
        }
    }

    /// 急に鳴って、すぐ消える音
    struct Hit: Equatable {
        var time: Double
        var level: Double
        /// まわり(前後 0.5 秒)よりどれだけ大きいか(dB)
        var strength: Double
    }

    /// 1 回の技
    struct Try: Equatable {
        /// 板を弾いた所
        var pop: Double
        /// 着地した所(続けて決めた技をつないだときは、最後の着地)
        var landing: Double
        /// 技らしさ 0...1
        var score: Double
        /// 決まったか。1 = 決まった、0 = 転んだ・板が離れた、0.5 = 分からない
        var made: Double
        /// 続けて決めた技をつないだとき、最後の技を弾いた所
        var lastPop: Double? = nil
        /// 滑っている人が、絵に見えている範囲(SkateEyes で分かったときだけ)
        var seenFrom: Double? = nil
        var seenTo: Double? = nil
        /// 弾く所と着地がおおよそのときの、動きの始まりと、おさまる所(SkateEyes で分かったときだけ)
        var movesFrom: Double? = nil
        var movesTo: Double? = nil
        /// その外側で、はっきり写っている長さ(秒)。カメラを大きく振って、ぼけた所までは使わない
        var clearBefore = 0.8
        var clearAfter = 0.8
        /// その素材で、最後の挑戦か
        var isLast = false
        /// 弾く所と着地が、おおよそか(絵の動きだけから見つけた技)
        var isRough = false

        var isMade: Bool { made >= 0.65 }
        var isMissed: Bool { made <= 0.35 }
    }

    // MARK: - 会場の曲

    /// 会場で大きな曲が流れ続けている素材か(素材ごとに)。静かになる間が無く、低い音の強弱が、同じ間隔でくり返している。
    /// 車輪・風・人の声は、ずっと大きくても、低い音の強弱がそろわない。
    /// 短い動画は、1 本では分かりにくいので、全部まとめて聞く(同じ場所で続けて撮った物が多い)
    static func loudMusic(in all: [Levels]) -> [Bool] {
        let size = 600
        /// 静かな間の大きさと、低い音の割合
        let places = all.map { levels -> (floor: Double, low: Double) in
            guard !levels.low.isEmpty, levels.full.count == levels.low.count else { return (-120, -120) }
            return (SkateEyes.share(levels.full, 0.05), SkateEyes.share(zip(levels.low, levels.full).map { $0 - $1 }, 0.5))
        }
        let beats = zip(all, places).map { levels, place -> [Double] in
            let n = levels.low.count
            guard n >= 500, place.floor > -32, place.low > -14 else { return [] }
            guard n >= size else { return [beat(in: levels.low[...])] }
            return stride(from: 0, through: n - size, by: size / 2).map { beat(in: levels.low[$0..<($0 + size)]) }
        }
        let isThere = SkateEyes.share(beats.flatMap { $0 }, 0.6) >= 0.21
        return zip(places, beats).map { place, own in
            // 長い動画は、自分の音で分かる
            if own.count >= 3 { return SkateEyes.share(own, 0.5) >= (isThere ? 0.18 : 0.2) }
            return isThere && place.floor > -40 && place.low > -17 && (own.max() ?? 1) >= 0.16
        }
    }

    /// 音が大きくなる所が、同じ間隔(0.28〜1 秒)で並んでいる度合い(ばらばらなら 0 に近い)
    static func beat(in part: ArraySlice<Double>) -> Double {
        let level = Array(part)
        let n = level.count
        guard n > 320 else { return 0 }
        let smooth = level.indices.map { (level[max(0, $0 - 1)] + level[$0] + level[min(n - 1, $0 + 1)]) / 3 }
        var rise = (4..<n).map { min(12, max(0, smooth[$0] - smooth[$0 - 4])) }
        let middle = rise.reduce(0, +) / Double(rise.count)
        for i in rise.indices { rise[i] -= middle }
        var power = 1e-9
        for value in rise { power += value * value }
        let count = rise.count
        let reach = min(count - 200, 420)
        let same = (0..<reach).map { lag -> Double in
            var sum = 0.0
            for i in lag..<count { sum += rise[i] * rise[i - lag] }
            return sum / power * Double(count) / Double(count - lag)
        }
        var best = 0.0
        for lag in 28...100 where 4 * lag + 3 <= reach {
            var on = 0.0
            for k in 1...4 { on += (same[(k * lag - 2)...(k * lag + 2)].max() ?? 0) / 4 }
            var off = 0.0
            for k in 1...3 {
                let between = k * lag + lag / 2
                off += same[(between - 2)...(between + 2)].reduce(0, +) / 15
            }
            best = max(best, on - off)
        }
        return best
    }

    // MARK: - 急な音

    static func hits(in levels: Levels) -> [Hit] {
        let sharp = levels.sharp
        let n = sharp.count
        guard n > 20, levels.full.count == n else { return [] }
        let base = runningMedian(sharp, reach: 50)
        var found: [Hit] = []
        for i in 2..<(n - 2) {
            let value = sharp[i]
            guard value - base[i] >= 8 else { continue }
            // いちばん大きいマスか
            var isPeak = true
            for j in max(0, i - 5)...min(n - 1, i + 5) where sharp[j] > value { isPeak = false }
            guard isPeak else { continue }
            // 急に立ち上がるか
            let head = max(0, i - 6)..<max(1, i - 2)
            var before = 0.0
            for j in head { before += sharp[j] }
            guard value - before / Double(head.count) >= 6 else { continue }
            // 低い音ばかり(風・こもった音)ではないか
            let plain = max(levels.full[i - 1], levels.full[i], levels.full[i + 1])
            guard value - plain >= -20 else { continue }
            // すぐ消えるか(60 ミリ秒より長く続く音は、声やこすれる音)
            var first = i
            while first > 0, sharp[first - 1] > value - 6 { first -= 1 }
            var last = i
            while last < n - 1, sharp[last + 1] > value - 6 { last += 1 }
            guard last - first + 1 <= 6 else { continue }
            let hit = Hit(time: (Double(i) + 0.5) * step, level: value, strength: value - base[i])
            // 前の車輪と後ろの車輪のように、続けて鳴った音は、強い方だけにする
            if let previous = found.last, hit.time - previous.time < 0.085 {
                if hit.level > previous.level { found[found.count - 1] = hit }
            } else {
                found.append(hit)
            }
        }
        return found
    }

    /// 同じくらいの強さの音が、同じ間隔で 4 つ以上並んでいるか(歩く音・近くで流れている曲)
    static func isRegular(_ index: Int, in hits: [Hit]) -> Bool {
        let time = hits[index].time
        let near = around(time - 2.6, time + 2.6, from: index, in: hits)
            .filter { $0.strength > 0.5 * hits[index].strength }.map(\.time)
        for other in near {
            let gap = abs(other - time)
            guard gap >= 0.24, gap <= 0.85 else { continue }
            var count = 1
            for multiple in [-3.0, -2, -1, 1, 2, 3] {
                let expected = time + multiple * gap
                if near.contains(where: { abs($0 - expected) < 0.1 * gap + 0.01 }) { count += 1 }
            }
            if count >= 4 { return true }
        }
        return false
    }

    /// index の音の前後で、from〜to に鳴った音(長い動画でも、全部を見比べない)
    private static func around(_ from: Double, _ to: Double, from index: Int, in hits: [Hit]) -> ArraySlice<Hit> {
        var first = index
        while first > 0, hits[first - 1].time > from { first -= 1 }
        var last = index
        while last < hits.count - 1, hits[last + 1].time < to { last += 1 }
        return hits[first...last]
    }

    // MARK: - 技

    /// 音の並びから技を探す(始まりの順)。voices: 話している所(車輪の音が無い所での言葉の区切りを、技と間違えないため)
    static func tries(in levels: Levels, voices: [ClosedRange<Double>] = []) -> [Try] {
        let n = levels.sharp.count
        guard n >= 40 else { return [] }
        let found = hits(in: levels)
        guard !found.isEmpty else { return [] }
        let meter = Ruler(levels.sharp)
        let regular = found.indices.map { isRegular($0, in: found) }

        var pairs: [Try] = []
        for (k, landing) in found.enumerated() {
            var best: Try?
            let after = meter.rolling(from: landing.time + 0.15, to: landing.time + 0.95)
            let next = meter.mean(from: landing.time + 0.18, to: landing.time + 0.95)
            let near = around(landing.time - 2, landing.time, from: k, in: found)
            let first = max(12, Int((landing.time - 1.8) / step))
            let last = Int((landing.time - 0.16) / step)
            guard last > first else { continue }
            for i in first..<last {
                let pop = (Double(i) + 0.5) * step
                var popStrength = 0.0
                var popTime: Double?
                for m in near.indices where abs(near[m].time - pop) < 0.012 && near[m].time < landing.time - 0.1 {
                    popStrength = max(popStrength, near[m].strength * (regular[m] ? 0.4 : 1))
                    if popTime == nil { popTime = near[m].time }
                }
                let drop = meter.drop(at: i)
                guard popTime != nil || drop >= 7,
                      let before = meter.mean(from: pop - 0.5, to: pop - 0.02) else { continue }
                // 空中では、車輪の音が消える
                let gap = before - (meter.mean(from: pop + 0.05, to: landing.time - 0.03) ?? before)
                guard popTime != nil || gap >= 5 else { continue }
                let length = landing.time - pop
                var score = 0.38 * unit((landing.strength * (regular[k] ? 0.4 : 1) - 6) / 22)
                score += 0.24 * unit(popStrength / 20)
                score += 0.28 * unit(gap / 12)
                score += 0.10 * unit(drop / 20)
                score *= unit((length - 0.14) / 0.1) * min(1, max(0.3, 1.9 - length))
                // 間に同じくらい強い音がいくつもあれば、足音や、転がる板の音
                let inside = near.filter {
                    $0.time > pop + 0.05 && $0.time < landing.time - 0.05 && $0.strength > 0.6 * landing.strength
                }.count
                score *= pow(0.75, Double(inside))
                // 前か後ろで、車輪の音が続いているか
                let roll = max(meter.rolling(from: pop - 0.75, to: pop - 0.04), after)
                score *= 0.5 + 0.5 * roll
                let said = overlap(of: voices, with: (pop - 0.2)...(landing.time + 0.2)) / (length + 0.4)
                score *= 1 - 0.5 * unit(said) * (1 - roll)
                // 弾く音が無くて、そのあとに車輪の音でもない大きな音が続くのは、滑り終わって話し始めた声
                if popTime == nil, after < 0.3, let next, next > before - 6 { score *= 0.5 }
                if score > (best?.score ?? 0) {
                    best = Try(pop: popTime ?? pop, landing: landing.time, score: score, made: 0.5)
                }
            }
            if let best { pairs.append(best) }
        }

        // 強い順に、重ならないものを残す。1 つめは弱くても残す(そのクリップでいちばんそれらしい所)
        pairs.sort { $0.score > $1.score }
        var chosen: [Try] = []
        for pair in pairs {
            guard let strongest = chosen.first else {
                if pair.score >= 0.2 { chosen.append(pair) }
                continue
            }
            guard pair.score >= max(0.3, 0.55 * strongest.score) else { break }
            guard !chosen.contains(where: { pair.pop < $0.landing + 0.05 && pair.landing > $0.pop - 0.05 }) else { continue }
            chosen.append(pair)
        }
        return chosen.sorted { $0.pop < $1.pop }.map { item in
            var item = item
            item.made = success(of: item, hits: found, meter: meter)
            return item
        }
    }

    /// 決まったか(0...1)。着地のあとも、前と同じくらいの車輪の音が続けば決まった、小さくなった・板のはねる音が続けば転んだ。
    /// 車輪の音が聞き分けられないとき(遠い、自分も滑りながら撮った、声だけ)は 0.5 に近づける
    private static func success(of item: Try, hits: [Hit], meter: Ruler) -> Double {
        guard let before = meter.mean(from: item.pop - 0.7, to: item.pop - 0.04),
              let after = meter.mean(from: item.landing + 0.18, to: item.landing + 0.95) else { return 0.5 }
        let clatter = hits.filter { $0.time > item.landing + 0.08 && $0.time < item.landing + 1.2 && $0.strength > 9 }.count
        let made = unit(1 - (before - after - 3) / 9) * pow(0.72, Double(max(0, clatter - 1)))
        let roll = max(meter.rolling(from: item.pop - 0.75, to: item.pop - 0.04),
                       meter.rolling(from: item.landing + 0.15, to: item.landing + 0.95))
        var sure = unit(0.25 + roll)
        // 空中でも車輪の音が消えなければ、聞こえているのは別の板の音
        let gap = before - (meter.mean(from: item.pop + 0.05, to: item.landing - 0.03) ?? before)
        if clatter < 2 { sure *= unit(gap / 6) }
        return 0.5 + (made - 0.5) * sure
    }

    /// 2 秒以内に続けて決めた技は、1 つにつなぐ(間も滑り続けているので、途中で切らない)。longest: つないだ長さの上限(秒)
    static func joined(_ tries: [Try], levels: Levels? = nil, longest: Double = 7) -> [Try] {
        let meter = levels.map { Ruler($0.sharp) }
        var result: [Try] = []
        for item in tries.sorted(by: { $0.pop < $1.pop }) {
            guard let previous = result.last, previous.made > 0.5, item.pop - previous.landing <= 2,
                  item.landing - previous.pop <= longest,
                  meter.map({ $0.rolling(from: previous.landing + 0.12, to: item.pop - 0.04) >= 0.3
                                || item.pop - previous.landing < 0.5 }) ?? true else {
                result.append(item)
                continue
            }
            result[result.count - 1] = Try(pop: previous.pop, landing: item.landing, score: min(1, max(previous.score, item.score) + 0.1),
                                           made: item.made, lastPop: item.lastPop ?? item.pop)
        }
        return result
    }

    // MARK: - 計算の部品

    /// 大きさの列の、範囲ごとの平均・続く雑音らしさ
    private final class Ruler {
        private let values: [Double]
        private let totals: [Double]
        /// 音のない所の大きさ
        private let floor: Double
        private var known: [Int: Double] = [:]

        init(_ values: [Double]) {
            self.values = values
            var sum = 0.0
            var totals = [0.0]
            totals.reserveCapacity(values.count + 1)
            for value in values {
                sum += value
                totals.append(sum)
            }
            self.totals = totals
            let sorted = values.sorted()
            floor = sorted.isEmpty ? 0 : sorted[Int(0.05 * Double(sorted.count - 1))]
        }

        private func cells(_ from: Double, _ to: Double) -> Range<Int> {
            let lower = min(values.count, max(0, Int((from / SkateSound.step).rounded())))
            let upper = min(values.count, max(0, Int((to / SkateSound.step).rounded())))
            return lower..<max(lower, upper)
        }

        /// 平均の大きさ。短すぎる範囲は nil
        func mean(from: Double, to: Double) -> Double? {
            let range = cells(from, to)
            guard range.count >= 8 else { return nil }
            return (totals[range.upperBound] - totals[range.lowerBound]) / Double(range.count)
        }

        /// i のあたりで、音がどれだけ急に小さくなるか
        func drop(at i: Int) -> Double {
            guard i >= 3, i + 9 < values.count else { return 0 }
            let top = max(values[i - 3], values[i - 2], values[i - 1], values[i])
            return top - (totals[i + 9] - totals[i + 3]) / 6
        }

        /// 車輪の音のように、大きさのそろった雑音が続いているか(0...1)。声は大きさが動くので低くなる
        func rolling(from: Double, to: Double) -> Double {
            let range = cells(from, to)
            guard range.count >= 20 else { return 0 }
            let key = range.lowerBound &* 1_000 &+ range.count
            if let value = known[key] { return value }
            let sorted = values[range].sorted()
            func at(_ share: Double) -> Double { sorted[Int(share * Double(sorted.count - 1))] }
            let value = unit((at(0.4) - floor - 3) / 6) * unit((13 - (at(0.7) - at(0.2))) / 6)
            known[key] = value
            return value
        }
    }

    private static func unit(_ value: Double) -> Double { min(1, max(0, value)) }

    private static func overlap(of ranges: [ClosedRange<Double>], with range: ClosedRange<Double>) -> Double {
        ranges.reduce(0) { $0 + max(0, min($1.upperBound, range.upperBound) - max($1.lowerBound, range.lowerBound)) }
    }

    /// 前後 reach マスの中央値(端は、端の値が続くものとして数える)
    static func runningMedian(_ values: [Double], reach: Int) -> [Double] {
        let n = values.count
        guard n > 0, reach > 0 else { return values }
        func value(_ i: Int) -> Double { values[min(n - 1, max(0, i))] }
        var window = (-reach...reach).map { value($0) }.sorted()
        /// target 以上の最初の位置
        func place(_ target: Double) -> Int {
            var low = 0
            var high = window.count
            while low < high {
                let middle = (low + high) / 2
                if window[middle] < target { low = middle + 1 } else { high = middle }
            }
            return low
        }
        var result = [Double](repeating: 0, count: n)
        for i in 0..<n {
            result[i] = window[reach]
            window.remove(at: place(value(i - reach)))
            let next = value(i + reach + 1)
            window.insert(next, at: place(next))
        }
        return result
    }
}
