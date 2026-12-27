import XCTest
@testable import VideoEditor

/// 「音をきれいに」の中身: 雑音だけが下がり、演奏・景色の音は変わらないか。合成した音で測る
final class SoundCleanTests: XCTestCase {
    typealias Sound = [[Float]]
    static let rate = 48_000.0

    // MARK: 道具

    final class ArraySource: SoundSource {
        let rate: Double
        let data: Sound
        var channels: Int { data.count }
        var length: Int { data[0].count }
        private var at = 0
        init(_ data: Sound, rate: Double = SoundCleanTests.rate) { self.data = data; self.rate = rate }
        func rewind() { at = 0 }
        func read(_ out: [UnsafeMutablePointer<Float>], count: Int) -> Int {
            let n = min(count, length - at)
            for c in 0..<channels { data[c].withUnsafeBufferPointer { out[c].update(from: $0.baseAddress! + at, count: n) } }
            at += n
            return n
        }
    }

    /// いつも同じ並びの乱数
    struct Dice {
        var state: UInt64
        mutating func next() -> Double {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
        }
        mutating func normal() -> Double { (-2 * log(max(next(), 1e-12))).squareRoot() * cos(2 * .pi * next()) }
    }

    static func clean(_ x: Sound, _ plan: SoundCleanPlan, rate: Double = rate) throws -> (sound: Sound, findings: SoundCleanCore.Findings) {
        let core = try SoundCleanCore(source: ArraySource(x, rate: rate), plan: plan)
        try core.study()
        var out = Sound(repeating: [], count: x.count)
        try core.process { data, n in
            for c in 0..<x.count { out[c].append(contentsOf: UnsafeBufferPointer(start: data[c], count: n)) }
        }
        return (out, core.findings)
    }

    static func level(_ x: Sound, _ from: Double = 0, _ to: Double = .infinity, rate: Double = rate) -> Double {
        var s = 0.0, n = 0
        for c in x {
            let a = Int(from * rate), b = min(c.count, to.isFinite ? Int(to * rate) : c.count)
            guard b > a else { continue }
            for v in c[a..<b] { s += Double(v * v) }
            n += b - a
        }
        return 10 * log10(max(s / Double(max(n, 1)), 1e-20))
    }

    static func minus(_ a: Sound, _ b: Sound) -> Sound {
        a.indices.map { c in a[c].indices.map { i -> Float in a[c][i] - b[c][i] } }
    }
    static func plus(_ a: Sound, _ b: Sound) -> Sound {
        a.indices.map { c in a[c].indices.map { i -> Float in a[c][i] + b[c][i] } }
    }
    static func sine(_ f: Double, _ i: Int, _ rate: Double = rate) -> Double { sin(2 * Double.pi * f * Double(i) / rate) }

    /// 1 本の高さの音の大きさ(dB)
    static func tone(_ x: [Float], _ f: Double, _ from: Double, _ to: Double) -> Double {
        var re = 0.0, im = 0.0, w = 0.0
        let a = Int(from * rate), b = min(x.count, Int(to * rate))
        for i in a..<b {
            let h = 0.5 - 0.5 * cos(2 * .pi * Double(i - a) / Double(b - a)), p = 2 * .pi * f * Double(i) / rate
            re += Double(x[i]) * h * cos(p)
            im += Double(x[i]) * h * sin(p)
            w += h
        }
        return 20 * log10(max(2 * (re * re + im * im).squareRoot() / w, 1e-12))
    }

    /// 「サー」。bright: 高い所ほど強い
    static func hiss(_ seconds: Double, dB: Double, seed: UInt64, bright: Bool = false, twin: Bool = false) -> Sound {
        var dice = Dice(state: seed)
        let n = Int(seconds * rate), g = pow(10, dB / 20) / (bright ? 2.0.squareRoot() : 1)
        var out = Sound()
        for c in 0..<2 {
            if twin, c == 1 { out.append(out[0]); break }
            var last = 0.0
            out.append((0..<n).map { _ in
                let v = dice.normal(), x = bright ? v - last : v
                last = v
                return Float(x * g)
            })
        }
        return out
    }

    /// はじく弦 + 伸びる音 + 打楽器。rest の間は、だれも弾いていない
    static func song(_ seconds: Double, rests: [ClosedRange<Double>] = [0...1.6, 7...8.2], seed: UInt64 = 5) -> Sound {
        var dice = Dice(state: seed)
        let n = Int(seconds * rate)
        var y = [Double](repeating: 0, count: n)
        func free(_ t: Double, _ length: Double) -> Bool { !rests.contains { $0.lowerBound < t + length && $0.upperBound > t } && t + length < seconds }
        let notes = [196.0, 220, 246.94, 293.66, 329.63, 392, 440, 493.88, 587.33]
        var t = 0.0
        while t < seconds {
            let f = notes[Int(dice.next() * 8.999)], length = 1.2
            if free(t, length) {
                let start = Int(t * rate)
                for i in 0..<Int(length * rate) {
                    let s = Double(i) / rate, end = min(1, (length - s) / 0.1), rise = min(1, s / 0.002)
                    var v = 0.0
                    for h in 1...9 {
                        let k = Double(h), fall = exp(-s * (2 + 0.7 * k))
                        v += sine(f * k, i) / k * fall
                    }
                    y[start + i] += 0.16 * v * end * rise
                }
                if dice.next() < 0.5 {
                    for i in 0..<Int(0.12 * rate) {
                        let fall = exp(-Double(i) / rate / 0.02)
                        y[start + i] += 0.10 * dice.normal() * fall
                    }
                }
                if dice.next() < 0.4 {
                    let low = [55.0, 65.41, 73.42, 82.41][Int(dice.next() * 3.999)]
                    for i in 0..<Int(0.8 * rate) {
                        let fall = exp(-3 * Double(i) / rate), rise = min(1, Double(i) / 200)
                        y[start + i] += 0.2 * sine(low, i) * fall * rise
                    }
                }
            }
            t += 0.31
        }
        let right = y.indices.map { i -> Float in
            let late = i > 40 ? y[i - 40] : 0
            return Float(0.75 * y[i] + 0.2 * late)
        }
        return [y.map { Float($0) }, right]
    }

    private func show(_ text: String) { print("LAB sound \(text)") }

    // MARK: サー

    func testHissGoesDownAndTheMusicStays() throws {
        let music = Self.song(14)
        for (name, noise) in [("左右ばらばら", Self.hiss(14, dB: -52, seed: 1)), ("左右同じ・高い", Self.hiss(14, dB: -50, seed: 2, bright: true, twin: true))] {
            let x = Self.plus(music, noise)
            for amount in [9.0, 18.0] {
                let (y, found) = try Self.clean(x, SoundCleanPlan(noise: amount))
                XCTAssertEqual(y[0].count, x[0].count)
                let rest = Self.level(y, 0.4, 1.4) - Self.level(x, 0.4, 1.4), rest2 = Self.level(y, 7.3, 8.1) - Self.level(x, 7.3, 8.1)
                let before = Self.level(music, 2, 7) - Self.level(Self.minus(x, music), 2, 7), after = Self.level(music, 2, 7) - Self.level(Self.minus(y, music), 2, 7)
                show("\(name) \(amount) dB: 弾いていない所 \(rest) / \(rest2)、弾いている所の差 \(before) → \(after)、雑音 \(found.noiseLevel ?? 0)")
                XCTAssertLessThan(rest, -0.75 * amount, name)
                XCTAssertLessThan(rest2, -0.7 * amount, name)
                XCTAssertGreaterThan(after, before - 0.2, "演奏が傷ついている: \(name)")
            }
        }
    }

    /// 弾くのが止まらなくても、倍音の間から見つける
    func testHissUnderMusicThatNeverStops() throws {
        let music = Self.song(14, rests: []), noise = Self.hiss(14, dB: -50, seed: 3)
        let (y, found) = try Self.clean(Self.plus(music, noise), SoundCleanPlan(noise: 12))
        XCTAssertFalse(found.noise.isEmpty)
        let before = Self.level(noise, 1, 12), after = Self.level(Self.minus(y, music), 1, 12)
        show("止まらない演奏: 雑音 \(before) → \(after)")
        XCTAssertLessThan(after, before - 1)
    }

    func testCleanMusicIsNotTouched() throws {
        let music = Self.song(12)
        let (y, found) = try Self.clean(music, SoundCleanPlan(noise: 18, hum: 1, wind: 1))
        show("雑音なし: 見つけた物 \(found.noise.filter { $0 > 0 }.count) 本 / \(found.hum) / 風 \(found.wind)、差 \(Self.level(Self.minus(y, music)) - Self.level(music))")
        XCTAssertTrue(found.hum.isEmpty)
        XCTAssertLessThan(Self.level(Self.minus(y, music)), Self.level(music) - 50)
    }

    /// 雨・川・波のように、ずっと同じ音は、それが聞かせたい音
    func testRainStaysAsItIs() throws {
        let rain = Self.hiss(10, dB: -28, seed: 9)
        let (y, found) = try Self.clean(rain, SoundCleanPlan(noise: 18, wind: 1))
        XCTAssertTrue(found.isEmpty)
        XCTAssertLessThan(Self.level(Self.minus(y, rain)), -110)
    }

    /// 伸びる音は小さくならず、たたいた音の頭も欠けない
    func testTonesAndHitsKeepTheirSize() throws {
        let seconds = 10.0, n = Int(seconds * Self.rate)
        let pitches = [41.2, 110, 440, 1000, 4000, 8000]
        var y = [Double](repeating: 0, count: n)
        for (j, f) in pitches.enumerated() {
            let from = Int((2 + Double(j)) * Self.rate)
            let long = Int(0.9 * Self.rate)
            for i in 0..<long {
                let edge = min(1, Double(i) / 480, Double(long - i) / 480)
                y[from + i] += 0.02 * Self.sine(f, i) * edge
            }
        }
        var dice = Dice(state: 4)
        for j in 0..<3 {
            let from = Int((8.2 + 0.5 * Double(j)) * Self.rate)
            for i in 0..<Int(0.05 * Self.rate) {
                let fall = exp(-Double(i) / Self.rate / 0.012)
                y[from + i] += 0.05 * dice.normal() * fall
            }
        }
        let clean = [y.map { Float($0) }, y.map { Float($0) }]
        let (out, found) = try Self.clean(Self.plus(clean, Self.hiss(seconds, dB: -60, seed: 6)), SoundCleanPlan(noise: 18))
        XCTAssertFalse(found.noise.isEmpty)
        for (j, f) in pitches.enumerated() {
            let a = 2.1 + Double(j), change = Self.tone(out[0], f, a, a + 0.7) - Self.tone(clean[0], f, a, a + 0.7)
            show("\(f) Hz: \(change) dB")
            XCTAssertLessThan(abs(change), 0.5, "\(f) Hz")
        }
        for j in 0..<3 {
            let a = 8.2 + 0.5 * Double(j), change = Self.level(out, a, a + 0.01) - Self.level(clean, a, a + 0.01)
            show("たたいた頭 \(change) dB")
            XCTAssertLessThan(abs(change), 1)
        }
    }

    // MARK: ブーン

    func testHumGoesAndBassStays() throws {
        let seconds = 14.0, n = Int(seconds * Self.rate), music = Self.song(seconds)
        for mains in [50.03, 59.96] {
            var hum = Sound(repeating: [Float](repeating: 0, count: n), count: 2)
            for (h, g) in [(1, 1.0), (2, 0.8), (3, 0.5), (5, 0.3)] {
                for i in 0..<n {
                    let phase = 2 * Double.pi * mains * Double(h) * Double(i) / Self.rate
                    let v = 0.004 * g * sin(phase + Double(h))
                    hum[0][i] += Float(v)
                    hum[1][i] += Float(0.7 * v)
                }
            }
            let x = Self.plus(music, hum)
            let (y, found) = try Self.clean(x, SoundCleanPlan(hum: 1))
            show("\(mains) Hz: \(found.hum.map(\.frequency))")
            XCTAssertGreaterThanOrEqual(found.hum.count, 2)
            for line in found.hum {
                let h = (line.frequency / mains).rounded()
                XCTAssertEqual(line.frequency, mains * h, accuracy: 0.05)
                let change = Self.tone(y[0], mains * h, 0.1, 1.5) - Self.tone(x[0], mains * h, 0.1, 1.5)
                show("  \(mains * h) Hz: \(change) dB")
                XCTAssertLessThan(change, -10)
            }
            // 曲だけの所は変わらない
            XCTAssertLessThan(Self.level(Self.minus(y, Self.minus(x, hum)), 3, 6), Self.level(music, 3, 6) - 30)
        }
        // ずっと伸ばしている低い音(49 Hz)は、ブーンではない
        let drone = (0..<n).map { i -> Float in Float(0.1 * Self.sine(49, i) + 0.05 * Self.sine(98, i)) }
        XCTAssertTrue(try Self.clean([drone, drone], SoundCleanPlan(hum: 1)).findings.hum.isEmpty)
    }

    /// 伸ばした和音の「ファ」(349 Hz)は、50 Hz の 7 倍にとても近い。ずっと鳴っていても、消さない
    func testHeldNotesAreNotTakenForHum() throws {
        let names = ["ファ・ラ・ド": [[349.23, 440, 523.25]],
                     "ファが続く進行": [[349.23, 440, 523.25], [293.66, 349.23, 440], [233.08, 293.66, 349.23], [174.61, 220, 349.23]]]
        for (name, chords) in names {
            let seconds = 16.0, n = Int(seconds * Self.rate), length = n / chords.count
            var pad = [Double](repeating: 0, count: n)
            for (j, chord) in chords.enumerated() {
                for f in chord {
                    for i in 0..<length {
                        let edge = min(1, Double(i) / 4800, Double(length - i) / 4800), at = j * length + i
                        pad[at] += 0.05 * edge * (Self.sine(f, at) + 0.3 * Self.sine(2 * f, at) + 0.1 * Self.sine(3 * f, at))
                    }
                }
            }
            let x = Self.plus([pad.map { Float($0) }, pad.map { Float($0) }], Self.hiss(seconds, dB: -62, seed: 12))
            let (y, found) = try Self.clean(x, SoundCleanPlan(hum: 1))
            let change = Self.tone(y[0], 349.23, 1, 3) - Self.tone(x[0], 349.23, 1, 3)
            show("\(name): 見つけた線 \(found.hum.map(\.frequency))、ファの大きさの差 \(change) dB")
            XCTAssertTrue(found.hum.isEmpty, name)
            XCTAssertLessThan(abs(change), 0.1, name)
        }
    }

    // MARK: 風

    /// 低い所だけの、左右でばらばらな揺れ
    static func gusts(_ seconds: Double, twin: Bool, seed: UInt64) -> Sound {
        var dice = Dice(state: seed)
        let n = Int(seconds * rate)
        var out = Sound()
        for c in 0..<2 {
            if twin, c == 1 { out.append(out[0]); break }
            var a = 0.0, b = 0.0, d = 0.0
            let k = 2 * Double.pi * 55 / rate, h = 2 * Double.pi * 14 / rate
            out.append((0..<n).map { i in
                a += k * (dice.normal() - a)
                b += k * (a - b)
                d += h * (b - d)
                let t = Double(i) / rate, swell = pow(max(0, sin(2 * .pi * t / 2.6)), 2)
                return Float(14 * (b - d) * swell)
            })
        }
        return out
    }

    func testWindGoesDownAndTheSceneryStays() throws {
        let scene = Self.song(12, rests: [0...1.0], seed: 8)
        for twin in [false, true] {
            let wind = Self.gusts(12, twin: twin, seed: 21), quiet = scene.map { $0.map { $0 * 0.25 } }, x = Self.plus(quiet, wind)
            let (y, found) = try Self.clean(x, SoundCleanPlan(wind: 0.8))
            let before = Self.level(wind, 1, 11), after = Self.level(Self.minus(y, quiet), 1, 11)
            show("風(\(twin ? "左右同じ" : "左右ばらばら")): \(before) → \(after)、割合 \(found.wind)")
            XCTAssertGreaterThan(found.wind, 0.05)
            XCTAssertLessThan(after, before - 6)
        }
        // 風が無ければ、低い音もそのまま
        let (z, none) = try Self.clean(scene, SoundCleanPlan(wind: 1))
        show("風なし: 割合 \(none.wind)、差 \(Self.level(Self.minus(z, scene)) - Self.level(scene))")
        XCTAssertLessThan(Self.level(Self.minus(z, scene)), Self.level(scene) - 25)
    }

    // MARK: 音をととのえる・割れない

    func testFinishingKeepsTheLoudnessAndNeverClips() throws {
        let loud = Self.song(10, rests: [0...1]).map { $0.map { max(-1, min(1, $0 * 2.2)) } }
        for tone in [SoundTone.music, .voice] {
            let (y, found) = try Self.clean(loud, SoundCleanPlan(tone: tone, finish: 1))
            XCTAssertFalse(found.curve.isEmpty)
            let change = Self.level(y, 1, 9) - Self.level(loud, 1, 9), top = y.map { $0.map(abs).max() ?? 0 }.max() ?? 0
            show("ととのえる \(tone): 大きさの差 \(change)、いちばん大きい所 \(top)")
            XCTAssertLessThan(abs(change), 2.5)
            XCTAssertLessThanOrEqual(top, 0.991)
        }
    }

    func testLimiterOnlyTouchesWhatSticksOut() throws {
        let n = 48_000
        var x = [Float](repeating: 0, count: n)
        for i in 0..<n { x[i] = Float(0.5 * Self.sine(300, i)) }
        for i in 20_000..<20_300 { x[i] *= 3 }
        var out: [Float] = []
        let limiter = SoundLimiter(channels: 1, ceiling: 0.9, rate: Self.rate)
        x.withUnsafeMutableBufferPointer { p in
            var at = 0
            while at < n {
                let k = min(777, n - at)
                try? limiter.push([p.baseAddress! + at], k) { d, c in out.append(contentsOf: UnsafeBufferPointer(start: d[0], count: c)) }
                at += k
            }
        }
        try limiter.finish { d, c in out.append(contentsOf: UnsafeBufferPointer(start: d[0], count: c)) }
        XCTAssertEqual(out.count, n)
        XCTAssertLessThanOrEqual(out.map(abs).max() ?? 9, 0.9001)
        XCTAssertEqual(Array(out[0..<19_000]), Array(x[0..<19_000]))
        for i in 45_000..<n { XCTAssertEqual(out[i], x[i], accuracy: 0.002) }
    }

    // MARK: 形

    /// 1 サンプルもずれず、長さも同じ。モノラル・ほかの細かさ・とても短い音でも
    func testTimeAndLengthNeverMove() throws {
        for (rate, channels) in [(48_000.0, 1), (44_100.0, 2), (16_000.0, 1), (8_000.0, 1), (96_000.0, 2)] {
            for seconds in [0.02, 0.4, 3.3] {
                let n = Int(seconds * rate)
                var dice = Dice(state: 7)
                let mono = (0..<n).map { i -> Float in
                    let s = (Double(i) / rate).truncatingRemainder(dividingBy: 0.5)
                    let note = 0.3 * Self.sine(500, i, rate) * exp(-3 * s)
                    return Float(note + 0.001 * dice.normal())
                }
                var x = Sound(repeating: mono, count: channels)
                x[0][n / 2] = 0.95
                let (y, _) = try Self.clean(x, SoundCleanPlan(noise: 12, hum: 1, wind: 0.5, tone: .music, finish: 0.5), rate: rate)
                XCTAssertEqual(y.count, channels)
                for c in y { XCTAssertEqual(c.count, n, "\(rate) \(seconds)") }
                XCTAssertTrue(y.allSatisfy { $0.allSatisfy { $0.isFinite } })
                if seconds > 0.1 {
                    let top = y[0].map(abs).max() ?? 0
                    XCTAssertEqual(y[0].firstIndex { abs($0) == top }, n / 2, "\(rate) \(seconds)")
                }
            }
        }
    }
}
