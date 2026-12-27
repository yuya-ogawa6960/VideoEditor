import XCTest
@testable import VideoEditor

/// 実験: アプリに入っている本物の録音(太鼓・鐘・カズー・雨・カフェ…)で、「音をきれいに」を測る(本物には入れない)
final class RealTests: XCTestCase {
    typealias T = SoundCleanTests
    static let rate = 48_000.0

    static func load(_ name: String) throws -> [Float] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("wav/\(name).wav")
        let data = [UInt8](try Data(contentsOf: url))
        var at = 12
        while at + 8 < data.count {
            let size = Int(data[at + 4]) | Int(data[at + 5]) << 8 | Int(data[at + 6]) << 16 | Int(data[at + 7]) << 24
            if data[at] == 0x64, data[at + 1] == 0x61, data[at + 2] == 0x74, data[at + 3] == 0x61 {
                var out: [Float] = []
                out.reserveCapacity(size / 2)
                var i = at + 8
                let end = min(data.count, at + 8 + size) - 1
                while i < end {
                    let v = Int16(bitPattern: UInt16(data[i]) | UInt16(data[i + 1]) << 8)
                    out.append(Float(v) / 32768)
                    i += 2
                }
                return out
            }
            at += 8 + size + (size & 1)
        }
        return []
    }

    /// 0.5 秒ずつ重ねて、長くつなぐ
    static func loop(_ name: String, _ count: Int) throws -> [Float] {
        let x = try load(name), fade = 24_000
        var out = [Float](repeating: 0, count: count)
        var at = -fade
        while at < count {
            for i in 0..<x.count where at + i >= 0 && at + i < count {
                var g: Float = 1
                if i < fade { g = Float(i) / Float(fade) }
                if i >= x.count - fade { g = Float(x.count - i) / Float(fade) }
                out[at + i] += x[i] * g.squareRoot()
            }
            at += x.count - fade
        }
        return out
    }

    struct Take { var sound: [Float]; var parts: [(from: Int, to: Int)]; var gaps: [(from: Int, to: Int)] }

    static func take(_ names: [String], gap: Double) throws -> Take {
        var out = [Float](repeating: 0, count: Int(gap * rate)), parts: [(from: Int, to: Int)] = [], gaps: [(from: Int, to: Int)] = [(0, Int(gap * rate) - 4800)]
        for n in names {
            let x = try load(n), from = out.count
            out += x
            parts.append((from, out.count))
            out += [Float](repeating: 0, count: Int(gap * rate))
            gaps.append((parts.last!.to + 14_400, out.count - 4800))
        }
        return Take(sound: out, parts: parts, gaps: gaps)
    }

    static func level(_ x: [Float], _ places: [(from: Int, to: Int)]) -> Double {
        var s = 0.0, n = 0
        for p in places where p.to > p.from {
            for v in x[p.from..<min(p.to, x.count)] { s += Double(v * v) }
            n += p.to - p.from
        }
        return 10 * log10(max(s / Double(max(n, 1)), 1e-20))
    }
    static func text(_ v: Double) -> String { String(format: "%6.1f", v) }
    static func scaled(_ x: [Float], _ dB: Double) -> [Float] {
        let g = Float(pow(10, dB / 20))
        return x.map { $0 * g }
    }

    static let music = SoundCleanPlan(noise: 9, hum: 1, tone: .music, finish: 0)
    static let scene = SoundCleanPlan(noise: 7, hum: 1, wind: 0.5)
    static let takes: [(String, [String])] = [("太鼓・教会の鐘・カズー", ["festival_taiko", "church_bells", "kazoo", "kazoo"]),
                                              ("除夜の鐘・風鈴・鈴・ギター", ["temple_bell", "wind_chime", "sleigh_bells", "guitar_slide"]),
                                              ("ドラム・チャイム・踏切", ["drumroll_crash", "school_chime", "rail_crossing"])]

    static func noise(_ kind: String, _ count: Int) throws -> [Float] {
        if kind == "hiss" { return Array(T.hiss(Double(count) / rate + 1, dB: -30, seed: 9)[0].prefix(count)) }
        return try loop(kind, count)
    }

    func testRealPerformances() throws {
        for (title, names) in Self.takes {
            let t = try Self.take(names, gap: 1.6), loud = Self.level(t.sound, t.parts)
            let (same, f) = try T.clean([t.sound], Self.music)
            let change = zip(same[0], t.sound).map { $0 - $1 }
            print("LAB real \(title) 雑音なし: 変化 \(Self.text(Self.level(change, t.parts) - loud)) dB 見つけた雑音 \(f.noiseLevel.map(Self.text) ?? "なし") 使う \(!f.noise.isEmpty) ブーン \(f.hum.count)")
            for (kind, below) in [("hiss", 32.0), ("rain", 28), ("stream", 28), ("cafe", 25), ("city", 25)] {
                let raw = try Self.noise(kind, t.sound.count), all = [(from: 0, to: t.sound.count)]
                let n = Self.scaled(raw, loud - below - Self.level(raw, all))
                let x = zip(t.sound, n).map { $0 + $1 }
                let (made, g) = try T.clean([x], Self.music)
                let before = Self.level(x, t.gaps), after = Self.level(made[0], t.gaps)
                let error = Self.level(zip(made[0], t.sound).map { $0 - $1 }, t.parts), was = Self.level(n, t.parts)
                print("LAB real \(title) + \(kind): 休み \(Self.text(before)) → \(Self.text(after)) (\(Self.text(after - before))) 演奏のずれ \(Self.text(was)) → \(Self.text(error)) (\(Self.text(error - was))) 使う \(!g.noise.isEmpty) ブーン \(g.hum.count)")
            }
        }
    }

    func testRealScenery() throws {
        for name in ["rain", "stream", "waves", "cafe", "city", "murmur", "uguisu", "train_pass", "wind"] {
            let x = try Self.loop(name, Int(20 * Self.rate)), all = [(from: 0, to: x.count)]
            var line = "LAB scenery \(name):"
            for (title, plan) in [("まわりの音", Self.scene), ("歌・演奏", Self.music)] {
                let (made, f) = try T.clean([x], plan)
                let change = Self.level(zip(made[0], x).map { $0 - $1 }, all) - Self.level(x, all)
                line += " \(title) 変化 \(Self.text(change)) 大きさ \(Self.text(Self.level(made[0], all) - Self.level(x, all))) 雑音 \(!f.noise.isEmpty) 風 \(Self.text(f.wind)) ブーン \(f.hum.count) |"
            }
            print(line)
        }
    }

    /// スマホの録音: 静かになると、少しずつ音を大きくしてしまう(雑音も一緒に上がる)
    func testPhoneThatTurnsUpInSilence() throws {
        for (title, names) in Self.takes {
            let t = try Self.take(names, gap: 4), loud = Self.level(t.sound, t.parts)
            for (kind, below) in [("hiss", 34.0), ("rain", 32)] {
                let raw = try Self.noise(kind, t.sound.count), all = [(from: 0, to: t.sound.count)]
                let n = Self.scaled(raw, loud - below - Self.level(raw, all))
                var x = zip(t.sound, n).map { $0 + $1 }, want = t.sound
                var level: Float = 0.1, gain: Float = 1
                let fall = Float(exp(-1 / (1.5 * Self.rate)))
                for i in x.indices {
                    level = max(abs(x[i]), level * fall)
                    let aim = min(2.8, max(1, 0.12 / max(level, 1e-4)))
                    gain += (aim - gain) * (aim < gain ? 0.002 : 0.00003)
                    x[i] *= gain
                    want[i] *= gain
                }
                let (made, g) = try T.clean([x], Self.music)
                func at(_ s: Double, _ y: [Float]) -> Double {
                    Self.level(y, t.gaps.dropFirst().map { (from: $0.from + Int(s * Self.rate), to: $0.from + Int((s + 0.4) * Self.rate)) })
                }
                var line = "LAB phone \(title) + \(kind): 使う \(!g.noise.isEmpty)"
                for s in [0.0, 0.8, 1.6, 2.4, 3.0] { line += " [\(s)] \(Self.text(at(s, x)))→\(Self.text(at(s, made[0])))" }
                let was = Self.level(zip(x, want).map { $0 - $1 }, t.parts), error = Self.level(zip(made[0], want).map { $0 - $1 }, t.parts)
                print(line + " 演奏のずれ \(Self.text(was)) → \(Self.text(error))")
            }
        }
    }
}
