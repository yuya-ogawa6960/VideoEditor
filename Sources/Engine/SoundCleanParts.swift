import Foundation

// SoundCleanCore の部品: 順に読む窓・「ブーン」を探して引く物・音楽らしさ・飛び出しを抑える物

/// 前から順に読みながら、いま要る分だけを手元に置く。範囲の外は無音
final class SoundWindow {
    typealias Reading = (_ data: [UnsafeMutablePointer<Float>], _ at: Int, _ count: Int) -> Void

    private let source: SoundSource
    /// 読んだ分を、手元に置く前に見る・直す(元の音の 1 サンプルにつき 1 回だけ)
    private let onRead: Reading?
    private var store: SoundMatrix
    /// store の先頭の位置と、入っている数
    private var base = 0
    private var count = 0
    private var ended = false

    init(source: SoundSource, onRead: Reading? = nil) {
        self.source = source
        self.onRead = onRead
        store = SoundMatrix(source.channels, 65_536)
    }

    /// from より前は捨て、to の手前までを手元に置く
    func need(from: Int, to: Int) throws {
        while !ended, base + count < max(0, from) { try more(discardBefore: from, atLeast: from) }
        drop(before: from)
        while !ended, base + count < to { try more(discardBefore: from, atLeast: to) }
    }

    /// 残りを最後まで読む(手元には置かない)
    func finish() throws {
        while !ended { try more(discardBefore: base + count, atLeast: base + count + 32_768) }
    }

    func copy(channel c: Int, from: Int, count n: Int, to out: UnsafeMutablePointer<Float>) {
        let low = max(from, base), high = min(from + n, base + count)
        guard high > low else {
            out.update(repeating: 0, count: n)
            return
        }
        if low > from { out.update(repeating: 0, count: low - from) }
        (out + (low - from)).update(from: store[c] + (low - base), count: high - low)
        if high < from + n { (out + (high - from)).update(repeating: 0, count: from + n - high) }
    }

    private func drop(before: Int) {
        let gone = min(max(0, before - base), count)
        guard gone > 0 else { return }
        for c in 0..<source.channels {
            memmove(store[c], store[c] + gone, (count - gone) * MemoryLayout<Float>.size)
        }
        base += gone
        count -= gone
    }

    private func more(discardBefore: Int, atLeast: Int) throws {
        drop(before: discardBefore)
        let want = min(max(atLeast - base - count, 4096), 32_768)
        if count + want > store.columns {
            let larger = SoundMatrix(source.channels, (count + want) * 3 / 2)
            for c in 0..<source.channels { larger[c].update(from: store[c], count: count) }
            store = larger
        }
        let places = (0..<source.channels).map { store[$0] + count }
        let got = try source.read(places, count: want)
        guard got > 0 else {
            ended = true
            return
        }
        onRead?(places, base + count, got)
        count += got
    }
}

// MARK: - ブーン

/// 電源の音(50 / 60 Hz とその倍)を探す。1500 Hz くらいまで落とした音をとっておく(10 分のステレオで 7 MB)
final class HumListener {
    private let rate: Double
    private let channels: Int
    private let step: Int
    private let lowRate: Double
    private let reach: Int
    private let filter: [Float]
    private var tail: [[Float]]
    private var low: [[Float]]

    init(rate: Double, channels: Int) {
        self.rate = rate
        self.channels = channels
        step = max(1, Int((rate / 1500).rounded()))
        lowRate = rate / Double(step)
        reach = 8 * step
        let cut = 750 / rate, side = reach
        var taps = (-side...side).map { i -> Double in
            let x = 2 * cut * Double(i)
            let sinc = i == 0 ? 1 : sin(Double.pi * x) / (Double.pi * x)
            return sinc * (0.5 + 0.5 * cos(Double.pi * Double(i) / Double(side + 1)))
        }
        let total = taps.reduce(0, +)
        taps = taps.map { $0 / total }
        filter = taps.map { Float($0) }
        tail = Array(repeating: [Float](repeating: 0, count: side), count: channels)
        low = Array(repeating: [], count: channels)
    }

    func push(_ data: [UnsafeMutablePointer<Float>], _ count: Int) {
        for c in 0..<channels { tail[c].append(contentsOf: UnsafeBufferPointer(start: data[c], count: count)) }
        thin()
    }

    private func thin() {
        for c in 0..<channels where tail[c].count >= filter.count {
            let made = (tail[c].count - filter.count) / step + 1
            var out = [Float](repeating: 0, count: made)
            SoundMath.decimate(tail[c], step: step, filter: filter, &out, made)
            low[c].append(contentsOf: out)
            tail[c].removeFirst(made * step)
        }
    }

    /// フィルターで小さくなる分
    private func response(_ f: Double) -> Double {
        var s = 0.0
        for (i, h) in filter.enumerated() { s += Double(h) * cos(2 * Double.pi * f * Double(i - reach) / rate) }
        return max(s, 0.1)
    }

    func find() throws -> [HumTrack] {
        for c in 0..<channels { tail[c].append(contentsOf: [Float](repeating: 0, count: reach)) }
        thin()
        let count = low.map(\.count).min() ?? 0
        let span = Int((4 * lowRate).rounded()), hop = span / 4, size = 16_384
        guard count >= span + 4 * hop, span <= size, let fft = SoundFFT(size: size) else { return [] }
        var mono = [Float](repeating: 0, count: count)
        for c in 0..<channels { for i in 0..<count { mono[i] += low[c][i] / Float(channels) } }
        let window = (0..<span).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(span))) }
        let gain = window.reduce(0.0) { $0 + Double($1) }
        let resolution = lowRate / Double(size)
        let top = min(size / 2 - 2, Int(640 / resolution))
        let all = (count - span) / hop + 1
        let used = min(all, 240)
        let levels = SoundMatrix(used, top + 2)
        let frame = SoundMatrix(1, size), re = SoundMatrix(1, size / 2), im = SoundMatrix(1, size / 2), power = SoundMatrix(1, size / 2)
        for t in 0..<used {
            try Task.checkCancellation()
            frame.clear()
            let from = (all <= 240 ? t : t * all / used) * hop
            mono.withUnsafeBufferPointer { SoundMath.multiply($0.baseAddress! + from, window, frame[0], span) }
            fft.forward(frame[0], re[0], im[0])
            SoundMath.power(re[0], im[0], power[0], size / 2)
            for k in 0..<(top + 2) { levels[t][k] = 10 * log10f(max(power[0][k] / Float(gain * gain), 1e-20)) }
        }
        // 静かな時の大きさ(下から 2 割)と、にぎやかな時の大きさ(下から 8 割)
        var quiet: [Int: Float] = [:], busy: [Int: Float] = [:]
        func track(_ k: Int) -> Float {
            if let v = quiet[k] { return v }
            let v = (0..<used).map { levels[$0][k] }.sorted()
            quiet[k] = v[(used - 1) / 5]
            busy[k] = v[(used - 1) * 4 / 5]
            return v[(used - 1) / 5]
        }
        func around(_ g: Double) -> Float {
            var v: [Float] = []
            for middle in [g - 4, g + 4] {
                let first = max(0, Int(((middle - 2.5) / resolution).rounded()))
                let last = min(top, Int(((middle + 2.5) / resolution).rounded()))
                if first <= last { for k in first...last { v.append(track(k)) } }
            }
            v.sort()
            return v.isEmpty ? 0 : v[v.count / 2]
        }
        var best: (score: Double, lines: [SoundCleanCore.HumLine], rises: [Double]) = (0, [], [])
        for mains in [50.0, 60.0] {
            for shift in stride(from: -0.2, through: 0.201, by: 0.02) {
                var lines: [SoundCleanCore.HumLine] = [], rises: [Double] = [], score = 0.0
                for h in 1...10 {
                    let g = (mains + shift) * Double(h)
                    guard g < min(630, lowRate * 0.42) else { break }
                    let i = Int((g / resolution).rounded())
                    guard let k = (i - 2...i + 2).max(by: { track($0) < track($1) }), k > 0, k <= top else { continue }
                    let peak = track(k)
                    // まわりより細く高く立ち、大きさがほとんど変わらず、近くにもっと大きい音(低い音の裾)が無い
                    let rise = Double(peak - around(g)), steady = Double((busy[k] ?? peak) - peak)
                    let wide = Int((1.5 / resolution).rounded())
                    guard rise > 12, steady < 5, abs(Double(k) * resolution - g) < 0.13,
                          peak >= track(k - 1), peak >= track(k + 1),
                          !(max(0, k - wide)...min(top, k + wide)).contains(where: { track($0) > peak }) else { continue }
                    let a = Double(track(k - 1)), b = Double(peak), c = Double(track(k + 1))
                    let bend = a - 2 * b + c
                    let lean = bend < -1e-6 ? min(0.5, max(-0.5, 0.5 * (a - c) / bend)) : 0
                    let f = (Double(k) + lean) * resolution
                    lines.append(.init(frequency: f, size: pow(10, b / 20) / 2 / response(f)))
                    rises.append(rise)
                    score += min(rise, 40) - 12
                }
                if score > best.score + 1e-9 { best = (score, lines, rises) }
            }
        }
        guard isMains(best.lines, best.rises) else { return [] }
        return try best.lines.map { try follow($0, count) }
    }

    /// 電源の音と言えるか。1 本だけなら、50 / 60 / 100 / 120 Hz のどれかのとき。ずっと伸ばしている音も同じように見えて、
    /// ファ(349 Hz)は 50 Hz の 7 倍に重なる
    private func isMains(_ lines: [SoundCleanCore.HumLine], _ rises: [Double]) -> Bool {
        guard let first = lines.first, let rise = rises.first else { return false }
        if lines.count >= 3 { return true }
        return lines.count == 2 ? first.frequency < 185 : first.frequency < 125 && rise > 18
    }

    /// 1 本の線の大きさと向きを、8 秒の窓で追う。大きな音が鳴っている所は、ほとんど数えない
    private func follow(_ line: SoundCleanCore.HumLine, _ count: Int) throws -> HumTrack {
        let block = Int(lowRate / 16), blocks = count / block + 2, group = 8, reachBlocks = 64
        let window = (0..<(2 * block)).map { 0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(2 * block)) }
        let total = window.reduce(0, +)
        let turn = 2 * Double.pi * line.frequency / lowRate
        let size = line.size * response(line.frequency), back = 1 / response(line.frequency)
        let points = blocks / group + 2
        var res: [[Float]] = [], ims: [[Float]] = []
        // 1 区間ぶんの波。区間の頭の向きは、足し終えてから回す(長い録音で、全部の波を置いておかない)
        let wave = (0..<(2 * block)).map { i -> (c: Double, s: Double) in
            let p = turn * Double(i)
            return (cos(p), sin(p))
        }
        for c in 0..<channels {
            try Task.checkCancellation()
            var a = [(re: Double, im: Double, ok: Bool)](repeating: (0, 0, false), count: blocks)
            for b in 0..<blocks {
                var x = 0.0, y = 0.0, w = 0.0
                let start = (b - 1) * block
                for i in max(0, -start)..<max(max(0, -start), min(2 * block, count - start)) {
                    let v = Double(low[c][start + i]) * window[i]
                    x += v * wave[i].c
                    y -= v * wave[i].s
                    w += window[i]
                }
                guard w > 0.3 * total else { continue }
                let p = turn * Double(start), pc = cos(p), ps = sin(p)
                a[b] = ((x * pc + y * ps) / w, (y * pc - x * ps) / w, true)
            }
            var re = [Float](repeating: 0, count: points), im = re
            for j in 0..<points {
                let k = j * group
                let near = (max(0, k - reachBlocks)..<max(0, min(blocks, k + reachBlocks + 1))).filter { a[$0].ok }
                guard !near.isEmpty else { continue }
                var u = near.map { a[$0].re }.sorted()[near.count / 2], v = near.map { a[$0].im }.sorted()[near.count / 2]
                for _ in 0..<6 {
                    var sum = 0.0, su = 0.0, sv = 0.0
                    for b in near {
                        let h = pow(cos(Double.pi / 2 * Double(b - k) / Double(reachBlocks + 1)), 2)
                        let dx = a[b].re - u, dy = a[b].im - v
                        let q = h / (dx * dx + dy * dy + 0.0225 * size * size + 1e-30)
                        sum += q
                        su += q * a[b].re
                        sv += q * a[b].im
                    }
                    guard sum > 0 else { break }
                    u = su / sum
                    v = sv / sum
                }
                let shrink = min(1, 1.8 * size / max((u * u + v * v).squareRoot(), 1e-15)) * back
                re[j] = Float(u * shrink)
                im[j] = Float(v * shrink)
            }
            res.append(re)
            ims.append(im)
        }
        return HumTrack(line: line, turn: 2 * Double.pi * line.frequency / rate, grid: Double(block * group * step), re: res, im: ims)
    }
}

/// 見つけた線 1 本。作り直して引く
final class HumTrack {
    let line: SoundCleanCore.HumLine
    private let turn: Double
    /// re / im の間隔(元の音のサンプル数)
    private let grid: Double
    private let re: [[Float]]
    private let im: [[Float]]
    private let work = SoundMatrix(4, 2048)

    init(line: SoundCleanCore.HumLine, turn: Double, grid: Double, re: [[Float]], im: [[Float]]) {
        self.line = line
        self.turn = turn
        self.grid = grid
        self.re = re
        self.im = im
    }

    private func value(_ v: [Float], _ at: Int) -> Float {
        let p = Double(at) / grid, i = min(Int(p), v.count - 1), j = min(i + 1, v.count - 1)
        return v[i] + (v[j] - v[i]) * Float(min(1, p - Double(i)))
    }

    func subtract(from data: [UnsafeMutablePointer<Float>], at: Int, _ count: Int, share: Float) {
        var done = 0
        while done < count {
            let n = min(work.columns, count - done), start = at + done
            let phase = (turn * Double(start)).truncatingRemainder(dividingBy: 2 * Double.pi)
            SoundMath.wave(start: Float(phase), step: Float(turn), work[0], work[1], n)
            for c in 0..<data.count {
                let a = value(re[c], start), a2 = value(re[c], start + n), b = value(im[c], start), b2 = value(im[c], start + n)
                SoundMath.fade(work[0], from: 2 * share * a, step: 2 * share * (a2 - a) / Float(n), work[2], n)
                SoundMath.fade(work[1], from: 2 * share * b, step: 2 * share * (b2 - b) / Float(n), work[3], n)
                SoundMath.subtract(data[c] + done, work[2], data[c] + done, n)
                SoundMath.add(data[c] + done, work[3], data[c] + done, n)
            }
            done += n
        }
    }
}

// MARK: - 音楽らしさ

/// 雑音の何倍かを 3 通りにならして見て、どれかで大きければ「音がある」(0...1)
final class GainWork {
    /// 時間の前後のコマ数・高さの前後のビン数: 伸びる音 / 中くらい / 一瞬の音
    private static let shapes: [(time: Int, height: Int)] = [(6, 1), (2, 3), (0, 9)]
    private static let limit: Float = 2.7

    private let half: Int
    private let ratio: SoundMatrix
    private let raw: SoundMatrix
    private let wide: SoundMatrix
    private let sums: SoundMatrix

    init(rows: Int, half: Int) {
        self.half = half
        ratio = SoundMatrix(rows, half)
        raw = SoundMatrix(rows, half)
        wide = SoundMatrix(1, half + 32)
        sums = SoundMatrix(1, half)
    }

    /// 両わき reach 本を、端の値で埋めてから、2 × reach + 1 本の和をとる
    private func spread(_ row: UnsafeMutablePointer<Float>, _ reach: Int) {
        wide[0].update(repeating: row[0], count: reach)
        (wide[0] + reach).update(from: row, count: half)
        (wide[0] + reach + half).update(repeating: row[half - 1], count: reach)
        SoundMath.slidingSum(wide[0], 2 * reach + 1, sums[0], half)
    }

    func presence(_ power: SoundMatrix, _ inverse: [Float], _ shown: Range<Int>, into out: SoundMatrix) {
        let rows = shown.lowerBound + shown.upperBound
        for t in 0..<rows {
            SoundMath.multiply(power[t], inverse, ratio[t], half)
            SoundMath.clip(ratio[t], 0, 1000, ratio[t], half)
        }
        let line = SoundMatrix(1, half)
        for t in (shown.lowerBound - 1)..<(shown.upperBound + 1) {
            raw[t].update(repeating: 0, count: half)
            for shape in Self.shapes {
                line[0].update(from: ratio[t], count: half)
                if shape.time > 0 {
                    for d in 1...shape.time {
                        SoundMath.add(line[0], ratio[max(0, t - d)], line[0], half)
                        SoundMath.add(line[0], ratio[min(rows - 1, t + d)], line[0], half)
                    }
                }
                spread(line[0], shape.height)
                let cells = Float((2 * shape.time + 1) * (2 * shape.height + 1))
                SoundMath.scaleAdd(sums[0], 1 / (cells * Self.limit), -1, sums[0], half)
                SoundMath.clip(sums[0], 0, 1, sums[0], half)
                SoundMath.maximum(raw[t], sums[0], raw[t], half)
            }
        }
        for t in shown {
            SoundMath.add(raw[t - 1], raw[t], line[0], half)
            SoundMath.add(line[0], raw[t + 1], line[0], half)
            spread(line[0], 1)
            SoundMath.scale(sums[0], 1 / 9, out[t], half)
        }
    }
}

// MARK: - 飛び出しを抑える

/// 上限を超える所だけを、少し前からなめらかに下げる(割れない)。超えなければ、1 サンプルも変えない
final class SoundLimiter {
    private let block = 32
    private let channels: Int
    private let ceiling: Float
    private let reach: Int
    private let recover: Float
    private var store: SoundMatrix
    private var count = 0
    /// 次に渡す区間(store の先頭)
    private var next = 0
    /// 区間ごとの、下げたい倍率と、なめらかに戻した倍率。先頭が区間 base
    private var want: [Float] = []
    private var eased: [Float] = []
    private var base = 0
    private var ended = false

    init(channels: Int, ceiling: Float, rate: Double) {
        self.channels = channels
        self.ceiling = ceiling
        reach = max(1, Int(0.004 * rate / 32))
        recover = 1 - expf(-Float(32 / (0.08 * rate)))
        store = SoundMatrix(channels, 65_536)
    }

    func push(_ x: [UnsafeMutablePointer<Float>], _ n: Int, _ emit: ([UnsafeMutablePointer<Float>], Int) throws -> Void) throws {
        guard n > 0 else { return }
        if count + n > store.columns {
            let larger = SoundMatrix(channels, (count + n) * 3 / 2)
            for c in 0..<channels { larger[c].update(from: store[c], count: count) }
            store = larger
        }
        for c in 0..<channels { (store[c] + count).update(from: x[c], count: n) }
        count += n
        while (base + want.count - next + 1) * block <= count { measure(block) }
        try release(emit)
    }

    func finish(_ emit: ([UnsafeMutablePointer<Float>], Int) throws -> Void) throws {
        let known = (base + want.count - next) * block
        if known < count { measure(count - known) }
        ended = true
        try release(emit)
    }

    private func measure(_ n: Int) {
        let from = (base + want.count - next) * block
        var top: Float = 0
        for c in 0..<channels { top = max(top, SoundMath.peak(store[c] + from, n)) }
        want.append(top > ceiling ? ceiling / top : 1)
    }

    private func wanted(_ b: Int) -> Float { b >= base && b - base < want.count ? want[b - base] : 1 }
    private func ease(_ b: Int) -> Float { b >= base && b - base < eased.count ? eased[b - base] : 1 }

    private func gain(_ b: Int) -> Float {
        var s: Float = 0
        for k in (b - reach)...(b + reach) { s += ease(k) }
        return s / Float(2 * reach + 1)
    }

    private func release(_ emit: ([UnsafeMutablePointer<Float>], Int) throws -> Void) throws {
        let known = base + want.count
        // なめらかにするには、この先 reach + 1 区間を見る
        while base + eased.count < (ended ? known : known - reach - 1) {
            let b = base + eased.count
            var low: Float = 1
            for k in (b - reach - 1)...(b + reach + 1) { low = min(low, wanted(k)) }
            let back = ease(b - 1)
            var v = min(low, back + (1 - back) * recover)
            if v > 0.9999 { v = 1 }
            eased.append(v)
        }
        let limit = ended ? known : base + eased.count - reach - 1
        guard limit > next else { return }
        let blocks = limit - next
        for b in next..<limit {
            // まわりが全部 1 なら、そのまま
            var touched = false
            for k in (b - reach - 1)...(b + reach + 1) where ease(k) < 1 { touched = true; break }
            guard touched else { continue }
            let before = gain(b - 1), here = gain(b), after = gain(b + 1)
            let from = (b - next) * block
            for i in 0..<min(block, count - from) {
                let p = (Float(i) + 0.5) / Float(block) - 0.5
                let g = p < 0 ? here + (before - here) * -p : here + (after - here) * p
                for c in 0..<channels { store[c][from + i] *= g }
            }
        }
        let n = min(blocks * block, count)
        try emit((0..<channels).map { store[$0] }, n)
        for c in 0..<channels { memmove(store[c], store[c] + n, (count - n) * MemoryLayout<Float>.size) }
        count -= n
        next = limit
        let old = next - 2 * reach - 4 - base
        if old > 4096 {
            want.removeFirst(old)
            eased.removeFirst(old)
            base += old
        }
    }
}
