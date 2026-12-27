import Foundation

// =====================================================================
// 「音をきれいに」の中身。残したい音を壊さずに、「サー」「ブーン」「風」だけを下げる。
//
// - サー: 帯(1/3 オクターブ)ごとに、倍音の間のいちばん静かな所から雑音の大きさを読む(演奏が止まらなくても見つかる)。
//   長くならす・中くらい・一瞬 の 3 通りで見て、どれかで雑音より大きい所は、音楽としてそのまま通す
// - ブーン: 電源の音(50 / 60 Hz とその倍)。ずっと同じ高さで鳴る細い線だけを、作り直して引く
// - 風: 左右でばらばらに揺れる低い音(モノラルなら、上の音よりけた違いに大きい低い音)だけを、風のない時の大きさまで下げる
//
// 見つからない雑音には、何もしない。長さと時刻は変わらない(1 サンプルもずれない)。
// 前から 2 回読む(1 回目で調べ、2 回目で直す)。手元に置くのは数秒分だけ
// =====================================================================

/// 音を前から順に渡す物(ファイル・テスト用の配列)
protocol SoundSource: AnyObject {
    var rate: Double { get }
    var channels: Int { get }
    var length: Int { get }
    func rewind() throws
    /// 次の count 個までを、チャンネルごとに書く。戻り値: 書いた数(0 = 終わり)
    func read(_ out: [UnsafeMutablePointer<Float>], count: Int) throws -> Int
}

/// 行 × 列の数。途中の計算の入れ物
final class SoundMatrix {
    let rows: Int
    let columns: Int
    let start: UnsafeMutablePointer<Float>

    init(_ rows: Int, _ columns: Int) {
        self.rows = max(rows, 1)
        self.columns = max(columns, 1)
        start = .allocate(capacity: self.rows * self.columns)
        start.initialize(repeating: 0, count: self.rows * self.columns)
    }

    deinit { start.deallocate() }

    subscript(row: Int) -> UnsafeMutablePointer<Float> { start + row * columns }

    func clear() { start.update(repeating: 0, count: rows * columns) }
}

/// 音の好み。声・音楽で、持ち上げる所と引く所が違う
enum SoundTone: Equatable {
    case voice, music
}

struct SoundCleanPlan: Equatable {
    /// 「サー」を下げる大きさ(dB)。0 なら触らない
    var noise: Double = 0
    /// 「ブーン」を引く割合(0...1)
    var hum: Double = 0
    /// 風を下げる強さ(0...1)
    var wind: Double = 0
    var tone: SoundTone = .music
    /// 音をととのえる強さ(0...1)
    var finish: Double = 0
}

final class SoundCleanCore {
    struct HumLine: Equatable {
        /// Hz
        var frequency: Double
        /// 片側の大きさ
        var size: Double
    }

    /// 1 回目に読んで分かったこと
    struct Findings {
        /// ビンごとの雑音の大きさ(0 = 分からない)。空 = 消す雑音が無い
        var noise: [Float] = []
        /// 雑音の大きさ(dBFS。聞こえ方の重み付き)
        var noiseLevel: Double?
        var hum: [HumLine] = []
        /// 風の割合(0...1)
        var wind: Double = 0
        /// 音をととのえる曲線(ビンごとの倍率)。空 = なし
        var curve: [Float] = []
        var peak: Float = 0

        /// 消す雑音があったか
        var hasNoise: Bool { !noise.isEmpty || !hum.isEmpty || wind > 0 }
        var isEmpty: Bool { !hasNoise && curve.isEmpty }
    }

    let rate: Double
    let channels: Int
    let length: Int
    let plan: SoundCleanPlan
    private(set) var findings = Findings()

    private let source: SoundSource
    private let fft: SoundFFT
    private let size: Int
    private let hop: Int
    private let half: Int
    private let window: [Float]
    /// 聞こえ方の重み(A 特性)
    private let hearing: [Float]
    /// ビンの大きさの 2 乗の和 → 平均の大きさ
    private let unit: Double
    private var reader: SoundWindow
    private var humTracks: [HumTrack] = []
    private var windFloor: [Float] = []
    private var windIsMono = false

    /// 1 区間 = 24 コマ(約 0.25 秒)。長い素材では間を飛ばして、この数まで調べる
    private static let blockFrames = 24
    private static let maximumBlocks = 2400

    init(source: SoundSource, plan: SoundCleanPlan) throws {
        rate = source.rate
        channels = source.channels
        length = source.length
        self.source = source
        self.plan = plan
        size = rate > 70_000 ? 4096 : rate > 30_000 ? 2048 : 1024
        hop = size / 4
        half = size / 2
        guard length > 0, channels > 0, rate > 7000, let made = SoundFFT(size: size) else {
            throw SoundCleanError.unsupported
        }
        fft = made
        let n = size
        window = (0..<n).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(n))) }
        let step = rate / Double(n)
        hearing = (0..<(n / 2)).map { SoundCleanCore.weight(Double($0) * step) }
        let energy = window.reduce(0.0) { $0 + Double($1 * $1) }
        unit = 1 / (2 * Double(n) * energy)
        reader = SoundWindow(source: source)
    }

    private func bin(_ hertz: Double) -> Int {
        min(half, max(0, Int((hertz / rate * Double(size)).rounded())))
    }

    /// A 特性(大きさの 2 乗)
    private static func weight(_ f: Double) -> Float {
        let q = f * f
        let a = 148_693_636.0 * q * q
        let b = (q + 424.36) * ((q + 11_599.29) * (q + 544_496.41)).squareRoot() * (q + 148_693_636.0)
        return b > 0 ? Float(pow(a / b, 2) * 1.585) : 0
    }

    private static func dB(_ power: Double) -> Double { 10 * log10(max(power, 1e-20)) }

    // MARK: 1 回目: 調べる

    func study() throws {
        findings = Findings()
        humTracks = []
        windFloor = []
        let listener = plan.hum > 0 ? HumListener(rate: rate, channels: channels) : nil
        try source.rewind()
        reader = SoundWindow(source: source) { [unowned self] data, _, count in
            for c in 0..<channels { findings.peak = max(findings.peak, SoundMath.peak(data[c], count)) }
            listener?.push(data, count)
        }
        let count = Self.blockFrames, span = count * hop
        let total = length >= size + (count - 1) * hop ? (length - size - (count - 1) * hop) / span + 1 : 0
        let stride = max(1, (total + Self.maximumBlocks - 1) / Self.maximumBlocks)
        let used = total == 0 ? 0 : (total + stride - 1) / stride
        let edges = bandEdges()
        let blocks = SoundMatrix(used, half)
        // 区間の中での動き(3 コマずつ、8 つ)
        let quarters = SoundMatrix(used * 8, edges.count)
        var apart = [Double](repeating: 0, count: used)
        var tilt = [Double](repeating: 0, count: used)
        var together = [Double](repeating: 1, count: used)

        if used > 0, plan.noise > 0 || plan.wind > 0 || plan.finish > 0 {
            let frame = SoundMatrix(1, size), re = SoundMatrix(channels, half), im = SoundMatrix(channels, half)
            let power = SoundMatrix(1, half), small = SoundMatrix(1, half), scratch = SoundMatrix(1, half)
            let low = 1...max(1, bin(150)), high = bin(400)..<max(bin(400) + 1, bin(1600))
            for b in 0..<used {
                try Task.checkCancellation()
                let from = b * stride * span
                try reader.need(from: from, to: from + (count - 1) * hop + size)
                var cross = (re: 0.0, im: 0.0), sides = (0.0, 0.0)
                for f in 0..<count {
                    if f % 3 == 0 { small.clear() }
                    for c in 0..<channels {
                        transform(channel: c, at: from + f * hop, frame[0], re[c], im[c])
                        SoundMath.power(re[c], im[c], power[0], half)
                        power[0][0] = re[c][0] * re[c][0]
                        SoundMath.add(small[0], power[0], small[0], half)
                        if plan.wind > 0, channels == 2 {
                            let s = Double(SoundMath.sum(power[0] + low.lowerBound, low.count))
                            if c == 0 { sides.0 += s } else { sides.1 += s }
                        }
                    }
                    if plan.wind > 0, channels == 2 {
                        for k in low {
                            cross.re += Double(re[0][k] * re[1][k] + im[0][k] * im[1][k])
                            cross.im += Double(im[0][k] * re[1][k] - re[0][k] * im[1][k])
                        }
                    }
                    if f % 3 == 2 {
                        SoundMath.scale(small[0], 1 / Float(3 * channels), small[0], half)
                        SoundMath.add(blocks[b], small[0], blocks[b], half)
                        for (i, e) in edges.enumerated() {
                            quarters[b * 8 + f / 3][i] = Self.between(small[0] + e.from, e.to - e.from, scratch[0])
                        }
                    }
                }
                SoundMath.scale(blocks[b], 1 / 8, blocks[b], half)
                let a = Double(SoundMath.sum(blocks[b] + low.lowerBound, low.count)) / Double(low.count)
                let u = Double(SoundMath.sum(blocks[b] + high.lowerBound, high.count)) / Double(high.count)
                tilt[b] = Self.dB(a) - Self.dB(u)
                if channels == 2 {
                    together[b] = (cross.re * cross.re + cross.im * cross.im).squareRoot() / max((sides.0 * sides.1).squareRoot(), 1e-12)
                }
            }
        }
        // 残りも読む(ブーン・いちばん大きい所のため)
        try reader.finish()

        if used > 0, plan.noise > 0 { findNoise(blocks, quarters, edges, used) }
        if used > 0, plan.wind > 0 {
            windIsMono = channels != 2 || Self.quantile(together, 0.2) > 0.98
            for b in 0..<used { apart[b] = Self.windiness(tilt: tilt[b], together: together[b], mono: windIsMono) }
            findWind(blocks, apart, used)
        }
        if used > 0, plan.finish > 0 { findCurve(blocks, used) }
        if let listener {
            let found = try listener.find()
            findings.hum = found.map(\.line)
            humTracks = found
        }
    }

    /// 帯の区切り(低い所は広め、200 Hz から上は 1/3 オクターブ)
    private func bandEdges() -> [(from: Int, to: Int)] {
        var hertz: [Double] = [0, 60, 100, 160]
        var f = 200.0
        while f < rate / 2 {
            hertz.append(f)
            f *= pow(2, 1.0 / 3)
        }
        var cuts = Set(hertz.map { Int(($0 / rate * Double(size)).rounded()) }.filter { $0 < half })
        cuts.insert(half)
        let sorted = cuts.sorted()
        return zip(sorted, sorted.dropFirst()).map { (from: $0, to: $1) }
    }

    /// 帯の中の、低いほうの 1/4 の大きさ(倍音の間)。細い帯は平均
    private static func between(_ x: UnsafePointer<Float>, _ n: Int, _ scratch: UnsafeMutablePointer<Float>) -> Float {
        guard n >= 12 else { return SoundMath.sum(x, n) / Float(max(n, 1)) }
        scratch.update(from: x, count: n)
        SoundMath.sort(scratch, n)
        return scratch[n / 4] * 1.2
    }

    private static func quantile(_ values: [Double], _ q: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        let s = values.sorted()
        let p = q * Double(s.count - 1), i = Int(p)
        return i + 1 < s.count ? s[i] + (s[i + 1] - s[i]) * (p - Double(i)) : s[i]
    }

    private func findNoise(_ blocks: SoundMatrix, _ quarters: SoundMatrix, _ edges: [(from: Int, to: Int)], _ used: Int) {
        guard used >= 6 else { return }
        let scratch = SoundMatrix(1, max(half, used))
        var noise = [Float](repeating: 0, count: half)
        for (i, e) in edges.enumerated() {
            let width = e.to - e.from, narrow = 1 / Double(width).squareRoot()
            let limit = 1 + 3 * narrow
            var level = [Double](repeating: -200, count: used)
            var steady: [Int] = []
            for b in 0..<used {
                level[b] = Self.dB(Double(Self.between(blocks[b] + e.from, width, scratch[0])) * unit * Double(half))
                let v = (0..<8).map { Self.dB(Double(quarters[b * 8 + $0][i])) }
                let mean = v.reduce(0, +) / 8
                let spread = (v.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / 8).squareRoot()
                let slope = abs(v[4...].reduce(0, +) / 4 - v[..<4].reduce(0, +) / 4)
                if level[b] > -115, spread < limit, slope < limit { steady.append(b) }
            }
            let heard = level.filter { $0 > -115 }
            guard steady.count >= 5, heard.count >= 6 else { continue }
            // いちばん下に、同じ大きさでかたまっている所
            let bottom = steady.map { level[$0] }.sorted()[2]
            let near = steady.filter { level[$0] < bottom + 2 + 2 * narrow }
            guard near.count >= 5 else { continue }
            let floor = near.reduce(0) { $0 + level[$1] } / Double(near.count)
            // もっと静かな時があるなら、それは床ではない(弱く弾き続けている音など)
            if Double(heard.filter { $0 < floor - 3 }.count) > 0.02 * Double(heard.count) { continue }
            let picked = near.count > 200 ? (0..<200).map { near[$0 * near.count / 200] } : near
            let cap = Float(pow(10, floor / 10) / (unit * Double(half)) * 2)
            for k in e.from..<e.to {
                for (j, b) in picked.enumerated() { scratch[0][j] = blocks[b][k] }
                SoundMath.sort(scratch[0], picked.count)
                noise[k] = min(scratch[0][picked.count / 2] * 1.05, cap)
            }
        }
        guard noise.contains(where: { $0 > 0 }) else { return }
        // 細く立った所(まだ残っている音・ブーン)は、雑音に数えない
        var middle = noise
        for k in 0..<half where noise[k] > 0 {
            let around = (k - 12...k + 12).map { noise[min(half - 1, max(0, $0))] }.sorted()
            if around[12] > 0 { middle[k] = min(noise[k], around[12] * 1.6) }
        }
        for k in 0..<half where noise[k] > 0 {
            noise[k] = (middle[max(0, k - 1)] + middle[k] + middle[min(half - 1, k + 1)]) / 3
        }
        // 前に出ている音が無い(雨・川など、ずっと同じ音)なら、それが聞かせたい音。聞こえないほど小さい雑音も、触らない
        let loud = (0..<used).map { Self.dB(Double(SoundMath.dot(blocks[$0], hearing, half)) * unit) }
        let quiet = Self.dB(Double(noise.withUnsafeBufferPointer { SoundMath.dot($0.baseAddress!, hearing, half) }) * unit)
        findings.noiseLevel = quiet
        if Self.quantile(loud, 0.95) - quiet > 8, quiet > -88 { findings.noise = noise }
    }

    // MARK: 風

    /// 0 = 風ではない … 1 = 風。左右がばらばら(同じ音の録音なら、上の音よりけた違いに大きい)な低い音
    private static func windiness(tilt: Double, together: Double, mono: Bool) -> Double {
        func rise(_ x: Double) -> Double { min(1, max(0, x)) }
        return mono ? rise((tilt - 20) / 8) : rise((0.8 - together) / 0.3) * rise((tilt - 8) / 6)
    }

    /// 風が届く高さ(700 Hz)まで
    private var windTop: Int { bin(700) }

    private func findWind(_ blocks: SoundMatrix, _ apart: [Double], _ used: Int) {
        let share = apart.reduce(0, +) / Double(used)
        let calm = (0..<used).filter { apart[$0] < 0.15 }
        guard share > 0.01 else { return }
        findings.wind = share
        let enough = Double(calm.count) > 0.08 * Double(used)
        windFloor = (0...windTop).map { k in
            let v = enough ? calm.map { Double(blocks[$0][k]) } : (0..<used).map { Double(blocks[$0][k]) }
            return Float(Self.quantile(v, enough ? 0.6 : 0.08))
        }
    }

    // MARK: 音をととのえる

    /// スマホの録音で足りなくなりやすい所(低音・きらめき)を足し、こもる所を引く。
    /// 雑音のほうが目立つ帯は、持ち上げない。全体の大きさは変えない
    private func findCurve(_ blocks: SoundMatrix, _ used: Int) {
        let loud = (0..<used).map { Self.dB(Double(SoundMath.dot(blocks[$0], hearing, half)) * unit) }
        let top = Self.quantile(loud, 0.95)
        guard top > -70 else { return }
        var song = [Double](repeating: 0, count: half)
        let picked = (0..<used).filter { loud[$0] > top - 20 }
        for b in picked { for k in 0..<half { song[k] += Double(blocks[b][k]) } }
        for k in 0..<half {
            song[k] /= Double(picked.count)
            if !findings.noise.isEmpty { song[k] = max(song[k] - Double(findings.noise[k]), song[k] * 0.01) }
        }
        let step = rate / Double(size)
        /// その帯で、音楽が雑音よりどれだけ大きいか(dB。雑音が無ければ十分)
        func clear(_ from: Double, _ to: Double) -> Double {
            guard !findings.noise.isEmpty else { return 60 }
            let r = bin(from)..<max(bin(from) + 1, bin(to))
            let n = r.reduce(0.0) { $0 + Double(findings.noise[min(half - 1, $1)]) }
            guard n > 0 else { return 60 }
            return Self.dB(r.reduce(0.0) { $0 + song[min(half - 1, $1)] }) - Self.dB(n) + plan.noise
        }
        func lift(_ gain: Double, _ from: Double, _ to: Double) -> Double { min(gain, max(0, (clear(from, to) - 12) / 3)) }
        func bell(_ f: Double, _ center: Double, _ width: Double) -> Double { exp(-0.5 * pow(log2(f / center) / width, 2)) }
        func shelf(_ f: Double, _ center: Double) -> Double { 1 / (1 + exp(-log2(f / center) / 0.35)) }
        let curve: (Double) -> Double
        switch plan.tone {
        case .music:
            let low = lift(4, 60, 150), middle = lift(3, 2000, 6000), air = lift(6, 7000, 14_000)
            curve = { low * bell($0, 95, 0.55) - 4 * bell($0, 300, 0.6) + middle * bell($0, 3500, 0.7) + air * shelf($0, 8000) }
        case .voice:
            let middle = lift(4, 2000, 5000), air = lift(5, 6000, 12_000)
            curve = { -14 * (1 - shelf($0, 75)) - 4 * bell($0, 260, 0.6) + middle * bell($0, 3200, 0.7) + air * shelf($0, 9000) }
        }
        var gains = (0..<half).map { k -> Double in
            let f = max(Double(k), 0.5) * step
            return pow(10, plan.finish * curve(f) / 20)
        }
        // 大きさをそろえる(大きいほうがきれいに聞こえてしまうので、比べられるように)
        var before = 0.0, after = 0.0
        for k in 1..<half {
            let f = Double(k) * step
            let w = f * f / (f * f + 60 * 60) * (1 + 1.5 * f * f / (f * f + 1500 * 1500))
            before += song[k] * w
            after += song[k] * w * gains[k] * gains[k]
        }
        if before > 0, after > 0 {
            let same = (before / after).squareRoot()
            for k in 0..<half { gains[k] *= same }
        }
        findings.curve = gains.map { Float($0) }
    }

    // MARK: 2 回目: 直す

    /// emit には、前から順に、元と同じ数だけ渡す
    func process(_ emit: ([UnsafeMutablePointer<Float>], Int) throws -> Void) throws {
        try source.rewind()
        reader = SoundWindow(source: source) { [unowned self] data, at, count in
            for track in humTracks { track.subtract(from: data, at: at, count, share: Float(plan.hum)) }
        }
        let limiter = SoundLimiter(channels: channels, ceiling: min(0.99, max(0.89, findings.peak)), rate: rate)
        guard !findings.noise.isEmpty || !windFloor.isEmpty || !findings.curve.isEmpty else {
            // 線を引くだけ(または何もしない)
            let block = 16_384, data = SoundMatrix(channels, block)
            var at = 0
            while at < length {
                try Task.checkCancellation()
                let n = min(block, length - at)
                try reader.need(from: at, to: at + n)
                for c in 0..<channels { reader.copy(channel: c, from: at, count: n, to: data[c]) }
                try limiter.push((0..<channels).map { data[$0] }, n, emit)
                at += n
            }
            try limiter.finish(emit)
            return
        }
        let inner = 256, edge = 8, rows = inner + 2 * edge
        let frames = (length + size - hop + hop - 1) / hop
        let re = (0..<channels).map { _ in SoundMatrix(rows, half) }, im = (0..<channels).map { _ in SoundMatrix(rows, half) }
        let power = SoundMatrix(rows, half), gains = SoundMatrix(rows, half)
        let work = GainWork(rows: rows, half: half)
        let frame = SoundMatrix(1, size), scratch = SoundMatrix(1, half)
        let output = SoundMatrix(channels, inner * hop + size)
        let floor = Float(pow(10, -plan.noise / 20))
        // 倍率 = base + slope × 音楽らしさ
        var base = [Float](repeating: 1, count: half), slope = [Float](repeating: 0, count: half), inverse = [Float](repeating: 1e12, count: half)
        if !findings.noise.isEmpty {
            for k in 0..<half where findings.noise[k] > 0 {
                base[k] = floor
                slope[k] = 1 - floor
                inverse[k] = 1 / findings.noise[k]
            }
        }
        let overlap: Float = 1 / 1.5
        var first = 0
        var emitted = 0
        while first < frames {
            try Task.checkCancellation()
            let last = min(frames, first + inner)
            // 前後 edge コマは、ならすために見るだけ
            let top = first - edge
            try reader.need(from: (first - edge) * hop - (size - hop), to: (last + edge) * hop + hop)
            for r in 0..<(last - first + 2 * edge) {
                let t = min(frames - 1, max(0, top + r))
                memset(power[r], 0, half * MemoryLayout<Float>.size)
                for c in 0..<channels {
                    transform(channel: c, at: t * hop - (size - hop), frame[0], re[c][r], im[c][r])
                    SoundMath.power(re[c][r], im[c][r], scratch[0], half)
                    scratch[0][0] = re[c][r][0] * re[c][r][0]
                    SoundMath.add(power[r], scratch[0], power[r], half)
                }
                SoundMath.scale(power[r], 1 / Float(channels), power[r], half)
            }
            let shown = edge..<(edge + last - first)
            if findings.noise.isEmpty {
                for r in shown { gains[r].update(repeating: 1, count: half) }
            } else {
                work.presence(power, inverse, shown, into: gains)
                for r in shown { SoundMath.multiplyAdd(gains[r], slope, base, gains[r], half) }
            }
            if !windFloor.isEmpty { calmWind(re, im, power, shown, gains) }
            for r in shown {
                if !findings.curve.isEmpty { SoundMath.multiply(gains[r], findings.curve, gains[r], half) }
                let offset = (r - edge) * hop
                for c in 0..<channels {
                    let above = im[c][r][0] * gains[r][half - 1]
                    im[c][r][0] = 0
                    SoundMath.multiply(re[c][r], gains[r], re[c][r], half)
                    SoundMath.multiply(im[c][r], gains[r], im[c][r], half)
                    im[c][r][0] = above
                    fft.inverse(re[c][r], im[c][r], frame[0])
                    SoundMath.multiply(frame[0], window, frame[0], size)
                    SoundMath.scale(frame[0], overlap, frame[0], size)
                    SoundMath.add(output[c] + offset, frame[0], output[c] + offset, size)
                }
            }
            // ここまでで決まった分を渡す。はじめの (size - hop) は詰め物
            let ready = (last - first) * hop
            let start = first * hop - (size - hop)
            let from = max(0, -start), to = min(ready, length - start)
            if to > from {
                try limiter.push((0..<channels).map { output[$0] + from }, to - from, emit)
                emitted += to - from
            }
            for c in 0..<channels {
                memmove(output[c], output[c] + ready, (output.columns - ready) * MemoryLayout<Float>.size)
                (output[c] + (output.columns - ready)).update(repeating: 0, count: ready)
            }
            first = last
        }
        // コマの終わりより後ろに残った分
        if emitted < length {
            let n = min(length - emitted, output.columns)
            try limiter.push((0..<channels).map { output[$0] }, n, emit)
        }
        try limiter.finish(emit)
    }

    private func transform(channel c: Int, at start: Int, _ frame: UnsafeMutablePointer<Float>,
                           _ re: UnsafeMutablePointer<Float>, _ im: UnsafeMutablePointer<Float>) {
        reader.copy(channel: c, from: start, count: size, to: frame)
        SoundMath.multiply(frame, window, frame, size)
        fft.forward(frame, re, im)
    }

    /// 風の所だけ、700 Hz より下を、風のない時の大きさまで下げる
    private func calmWind(_ re: [SoundMatrix], _ im: [SoundMatrix], _ power: SoundMatrix, _ shown: Range<Int>, _ gains: SoundMatrix) {
        let rows = shown.upperBound + shown.lowerBound, top = windTop
        let low = 1...max(1, bin(150)), high = bin(400)..<max(bin(400) + 1, bin(1600))
        var a = [Double](repeating: 0, count: rows), u = a, l = a, r = a, x = a, y = a
        for t in 0..<rows {
            a[t] = Double(SoundMath.sum(power[t] + low.lowerBound, low.count)) / Double(low.count)
            u[t] = Double(SoundMath.sum(power[t] + high.lowerBound, high.count)) / Double(high.count)
            guard !windIsMono else { continue }
            for k in low {
                let lr = re[0][t][k], li = im[0][t][k], rr = re[1][t][k], ri = im[1][t][k]
                l[t] += Double(lr * lr + li * li)
                r[t] += Double(rr * rr + ri * ri)
                x[t] += Double(lr * rr + li * ri)
                y[t] += Double(li * rr - lr * ri)
            }
        }
        func smooth(_ v: [Double], _ t: Int, _ reach: Int) -> Double {
            var s = 0.0
            for d in -reach...reach { s += v[min(rows - 1, max(0, t + d))] }
            return s / Double(2 * reach + 1)
        }
        let strongest = 30 * plan.wind
        var cut = [[Double]](repeating: [Double](repeating: 0, count: top + 1), count: rows)
        for t in max(0, shown.lowerBound - 2)..<min(rows, shown.upperBound + 2) {
            let tilt = Self.dB(smooth(a, t, 4)) - Self.dB(smooth(u, t, 4))
            var together = 1.0
            if !windIsMono {
                together = (pow(smooth(x, t, 4), 2) + pow(smooth(y, t, 4), 2)).squareRoot() / max((smooth(l, t, 4) * smooth(r, t, 4)).squareRoot(), 1e-12)
            }
            let share = Self.windiness(tilt: tilt, together: together, mono: windIsMono)
            guard share > 0 else { continue }
            for k in 0...top {
                var s = 0.0
                for d in -3...3 { s += Double(power[min(rows - 1, max(0, t + d))][k]) }
                let over = Self.dB(s / 7) - Self.dB(Double(windFloor[k])) - 3
                cut[t][k] = min(max(0, over), strongest) * share
            }
        }
        for t in shown {
            let mean = (0...top).map { k in (-2...2).reduce(0.0) { $0 + cut[t + $1][k] } / 5 }
            guard mean.contains(where: { $0 > 0.01 }) else { continue }
            for k in 0...top {
                let v = (mean[max(0, k - 1)] + 2 * mean[k] + mean[min(top, k + 1)]) / 4
                gains[t][k] *= Float(pow(10, -v / 20))
            }
        }
    }
}

enum SoundCleanError: LocalizedError {
    case unsupported

    var errorDescription: String? { String(localized: "対応していない音声形式です") }
}
