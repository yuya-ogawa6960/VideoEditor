import XCTest
@testable import VideoEditor

/// 作り物の音と絵の値(どれも計算で作る)
enum SkateSample {
    /// 毎回同じ並びになる乱数(0...1)
    struct Dice {
        var seed: UInt64
        mutating func next() -> Double {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(seed >> 33) / Double(UInt64(1) << 31)
        }
    }

    struct Trick {
        var pop: Double
        var landing: Double
        /// 着地のあとも滑り続けるか
        var isMade = true
    }

    /// 車輪の音 → 弾く音 → 空中(静か)→ 着地。転んだときは、板のはねる音がして、車輪の音が消える
    static func sound(seconds: Double, tricks: [Trick], rolling: Double = 0.05, hiss: Double = 0.002, seed: UInt64 = 7) -> [Float] {
        let rate = SkateSound.sampleRate
        var dice = Dice(seed: seed)
        var samples = [Double](repeating: 0, count: Int(seconds * rate))
        for i in samples.indices {
            let time = Double(i) / rate
            var level = rolling
            for trick in tricks {
                if time > trick.pop, time < trick.landing { level = 0 }
                if !trick.isMade, time > trick.landing, time < trick.landing + 1.6 { level = 0 }
            }
            samples[i] = (dice.next() * 2 - 1) * (level + hiss)
        }
        func hit(_ time: Double, _ strength: Double) {
            let first = Int(time * rate)
            for k in 0..<Int(0.05 * rate) where first + k < samples.count {
                samples[first + k] += (dice.next() * 2 - 1) * strength * exp(-Double(k) / (0.006 * rate))
            }
        }
        for trick in tricks {
            hit(trick.pop, 0.5)
            hit(trick.landing, 0.8)
            if !trick.isMade { for k in 1...4 { hit(trick.landing + 0.2 * Double(k) + 0.03 * Double(k * k), 0.6 / Double(k)) } }
        }
        return samples.map { Float($0) }
    }

    /// 会場で流れている曲(太鼓・ベース・人のざわめき)
    static func song(seconds: Double, beat: Double, loudness: Double = 0.14, seed: UInt64 = 9) -> [Float] {
        let rate = SkateSound.sampleRate
        var dice = Dice(seed: seed)
        var low = 0.0
        return (0..<Int(seconds * rate)).map { i in
            let time = Double(i) / rate
            let since = time.truncatingRemainder(dividingBy: beat)
            let kick = sin(2 * .pi * 62 * since) * exp(-since / 0.09)
            let bass = 0.45 * sin(2 * .pi * (since < beat / 2 ? 82 : 98) * time)
            low += 0.2 * (dice.next() * 2 - 1 - low)
            return Float(loudness * (kick + bass + 1.6 * low + 0.12 * (dice.next() * 2 - 1)))
        }
    }

    static func levels(_ samples: [Float]) -> SkateSound.Levels {
        var meter = SkateSound.Meter()
        for first in stride(from: 0, to: samples.count, by: 4_096) {
            meter.add(Array(samples[first..<min(samples.count, first + 4_096)]))
        }
        return meter.levels
    }

    /// 近くを滑った所(center 秒、幅 width 秒、広さ size)と、カメラを大きく振った所(pans)のある、マスの列
    static func looks(seconds: Double, near: [(center: Double, width: Double, size: Double)],
                      pans: [ClosedRange<Double>] = [], base: Double = 0.012, seed: UInt64 = 3) -> [SkateEyes.Look] {
        var dice = Dice(seed: seed)
        return (0..<Int(seconds * SkateEyes.fps)).map { i in
            let time = (Double(i) + 0.5) / SkateEyes.fps
            var look = SkateEyes.Look(area: base * (0.75 + 0.5 * dice.next()), speed: 0.01 + 0.01 * dice.next(), sharp: 800 + 200 * dice.next())
            for bump in near {
                let far = (time - bump.center) / bump.width
                look.area += bump.size * exp(-far * far)
            }
            if pans.contains(where: { $0.contains(time) }) {
                look.area += 0.25
                look.speed = 0.35
                look.sharp = 200
            }
            return look
        }
    }

    /// 模様のある背景を、カメラが (x, y) だけ動いて撮った格子。person: 人のいるマス
    static func grid(width: Int, height: Int, x: Double, y: Double, person: (x: Int, y: Int, width: Int, height: Int)? = nil) -> [Float] {
        // くり返しの無い、まだらな模様
        func corner(_ x: Int, _ y: Int, _ salt: Int) -> Double {
            var dice = Dice(seed: UInt64(bitPattern: Int64(x &* 73_856_093 ^ y &* 19_349_663 ^ salt &* 83_492_791)))
            for _ in 0..<3 { _ = dice.next() }
            return dice.next()
        }
        func noise(_ x: Double, _ y: Double, _ size: Double, _ salt: Int) -> Double {
            let (u, v) = (x / size, y / size)
            let (i, j) = (Int(u.rounded(.down)), Int(v.rounded(.down)))
            let (a, b) = (u - Double(i), v - Double(j))
            let top = corner(i, j, salt) * (1 - a) + corner(i + 1, j, salt) * a
            let bottom = corner(i, j + 1, salt) * (1 - a) + corner(i + 1, j + 1, salt) * a
            return top * (1 - b) + bottom * b
        }
        func shade(_ x: Double, _ y: Double) -> Double { 30 + 130 * noise(x, y, 9, 1) + 70 * noise(x, y, 3.3, 2) }
        return (0..<(width * height)).map { i in
            let column = i % width
            let row = i / width
            if let person, column >= person.x, column < person.x + person.width, row >= person.y, row < person.y + person.height {
                return Float(60 + 60 * (((column - person.x) / 2 + (row - person.y) / 2) % 2))
            }
            return Float(shade(Double(column) + x, Double(row) + y))
        }
    }
}

/// 音から技を探す
final class SkateSoundTests: XCTestCase {
    private func tries(_ samples: [Float], voices: [ClosedRange<Double>] = []) -> [SkateSound.Try] {
        SkateSound.tries(in: SkateSample.levels(samples), voices: voices)
    }

    func testFindsPopAndLanding() throws {
        for seed: UInt64 in 1...6 {
            let found = tries(SkateSample.sound(seconds: 7, tricks: [.init(pop: 3.2, landing: 3.7)], seed: seed))
            XCTAssertEqual(found.count, 1, "\(seed)")
            let item = try XCTUnwrap(found.first)
            XCTAssertEqual(item.pop, 3.2, accuracy: 0.05)
            XCTAssertEqual(item.landing, 3.7, accuracy: 0.05)
            XCTAssertTrue(item.isMade, "\(item)")
        }
    }

    func testAFallIsNotCalledASuccess() throws {
        for seed: UInt64 in 1...6 {
            let found = tries(SkateSample.sound(seconds: 7, tricks: [.init(pop: 3.2, landing: 3.7, isMade: false)], seed: seed))
            let item = try XCTUnwrap(found.max { $0.score < $1.score })
            XCTAssertEqual(item.pop, 3.2, accuracy: 0.3)
            XCTAssertFalse(item.isMade, "\(item)")
        }
    }

    func testSeveralTricksInOneTake() {
        let found = tries(SkateSample.sound(seconds: 24, tricks: [
            .init(pop: 4, landing: 4.45), .init(pop: 11, landing: 11.6, isMade: false), .init(pop: 19, landing: 19.5)
        ]))
        for expected in [4.0, 11, 19] {
            XCTAssertTrue(found.contains { abs($0.pop - expected) < 0.3 }, "\(expected): \(found)")
        }
    }

    func testRollingAloneHasNoTrick() {
        XCTAssertTrue(tries(SkateSample.sound(seconds: 10, tricks: [])).isEmpty)
        XCTAssertTrue(tries([Float](repeating: 0, count: 80_000)).isEmpty)
        XCTAssertTrue(tries([]).isEmpty)
    }

    /// 同じ間隔で鳴り続ける音(歩く音・曲)は、技にしにくい
    func testEvenStepsAreMarked() {
        let steps = (0..<12).map { SkateSound.Hit(time: 1 + 0.5 * Double($0), level: -10, strength: 20) }
        XCTAssertTrue(SkateSound.isRegular(5, in: steps))
        let few = [SkateSound.Hit(time: 1, level: -10, strength: 20), SkateSound.Hit(time: 1.5, level: -8, strength: 22)]
        XCTAssertFalse(SkateSound.isRegular(0, in: few))
    }

    private func hasLoudMusic(_ samples: [Float]) -> Bool { SkateSound.loudMusic(in: [SkateSample.levels(samples)]) == [true] }

    private func wind(seconds: Double, seed: UInt64) -> [Float] {
        var dice = SkateSample.Dice(seed: seed)
        var low = 0.0
        return (0..<Int(seconds * SkateSound.sampleRate)).map { _ in
            low += 0.03 * (dice.next() * 2 - 1 - low)
            return Float(1.5 * low + 0.01 * (dice.next() * 2 - 1))
        }
    }

    /// 短い動画は、全部まとめて聞けば、会場の曲に気づける
    func testLoudMusicIsNoticedInManyShortClips() {
        func parts(of samples: [Float], _ seconds: [Double]) -> [SkateSound.Levels] {
            var first = 0
            return seconds.map { length in
                let end = min(samples.count, first + Int(length * SkateSound.sampleRate))
                defer { first = end + 5_000 }
                return SkateSample.levels(Array(samples[first..<end]))
            }
        }
        let lengths = [5.4, 4.2, 6.5, 5.1, 7.8, 3.5]
        for beat in [0.42, 0.5, 0.63] {
            let clips = parts(of: SkateSample.song(seconds: 36, beat: beat), lengths)
            XCTAssertEqual(SkateSound.loudMusic(in: clips), lengths.map { _ in true }, "\(beat)")
            // 曲の無い所で撮った動画は、下げない
            let ride = SkateSample.levels(SkateSample.sound(seconds: 6, tricks: [.init(pop: 2.6, landing: 3.1)]))
            XCTAssertEqual(SkateSound.loudMusic(in: clips + [ride]).last, false, "\(beat)")
        }
        for seed: UInt64 in 1...5 {
            let clips = parts(of: wind(seconds: 36, seed: seed), lengths)
            XCTAssertEqual(SkateSound.loudMusic(in: clips), lengths.map { _ in false }, "\(seed)")
        }
        XCTAssertEqual(SkateSound.loudMusic(in: []), [])
    }

    /// 会場で大きな曲が流れていると分かる(足した曲とぶつからないように、撮ったときの音を下げるため)
    func testLoudMusicAtThePlaceIsNoticed() {
        for beat in [0.42, 0.5, 0.63] {
            let song = SkateSample.song(seconds: 20, beat: beat)
            XCTAssertTrue(hasLoudMusic(song), "\(beat)")
            // 滑る音が重なっていても分かる
            let ride = SkateSample.sound(seconds: 20, tricks: [.init(pop: 5, landing: 5.5), .init(pop: 13, landing: 13.6)], seed: 4)
            XCTAssertTrue(hasLoudMusic(zip(song, ride).map { $0 + $1 }), "\(beat)")
            // 遠くで小さく鳴っている曲は、下げるほどではない
            XCTAssertFalse(hasLoudMusic(song.map { $0 * 0.1 }), "\(beat)")
        }
    }

    func testOtherLoudSoundsAreNotMusic() {
        // 車輪の音だけ・風のような低い音・技の並び・短すぎる音
        XCTAssertFalse(hasLoudMusic(SkateSample.sound(seconds: 20, tricks: [], rolling: 0.2)))
        for seed: UInt64 in 1...5 { XCTAssertFalse(hasLoudMusic(wind(seconds: 20, seed: seed)), "\(seed)") }
        let tricks = (0..<6).map { SkateSample.Trick(pop: 2 + 3 * Double($0), landing: 2.5 + 3 * Double($0)) }
        XCTAssertFalse(hasLoudMusic(SkateSample.sound(seconds: 20, tricks: tricks, rolling: 0.2)))
        XCTAssertFalse(hasLoudMusic(SkateSample.song(seconds: 3, beat: 0.5)))
        XCTAssertEqual(SkateSound.loudMusic(in: [SkateSound.Levels()]), [false])
    }

    /// 続けて決めた技は 1 つにつなぐ。転んだあとの挑戦とはつながない
    func testTricksInARowBecomeOne() throws {
        let made = [SkateSound.Try(pop: 1, landing: 1.5, score: 0.6, made: 0.9), SkateSound.Try(pop: 2.6, landing: 3.1, score: 0.7, made: 0.9)]
        let line = try XCTUnwrap(SkateSound.joined(made).first)
        XCTAssertEqual(SkateSound.joined(made).count, 1)
        XCTAssertEqual(line.pop, 1)
        XCTAssertEqual(line.landing, 3.1)
        XCTAssertEqual(line.lastPop, 2.6)
        var fallen = made
        fallen[0].made = 0.1
        XCTAssertEqual(SkateSound.joined(fallen).count, 2)
        var apart = made
        apart[1].pop = 5
        apart[1].landing = 5.5
        XCTAssertEqual(SkateSound.joined(apart).count, 2)
    }

    /// 長い動画でも、すぐ終わる
    func testALongTakeIsQuick() {
        let tricks = (0..<60).map { SkateSample.Trick(pop: 4 + 9.7 * Double($0), landing: 4.5 + 9.7 * Double($0)) }
        let levels = SkateSample.levels(SkateSample.sound(seconds: 600, tricks: tricks))
        let start = Date()
        let found = SkateSound.tries(in: levels)
        XCTAssertLessThan(Date().timeIntervalSince(start), 20)
        XCTAssertGreaterThan(found.count, 50)
    }
}

/// 絵から滑っている場面を探す
final class SkateEyesTests: XCTestCase {
    private func passes(_ looks: [SkateEyes.Look]) -> [SkateEyes.Pass] {
        SkateEyes.passes(in: looks, reference: SkateEyes.reference(of: [looks]))
    }

    func testCameraMovementIsCancelled() {
        for (width, height) in [(45, 80), (80, 45)] {
            for (x, y) in [(0, 0), (3, -2), (-6, 4), (9, 3)] {
                let old = SkateSample.grid(width: width, height: height, x: 0, y: 0)
                let new = SkateSample.grid(width: width, height: height, x: Double(-x), y: Double(-y))
                let shift = SkateEyes.camera(from: old, to: new, width: width, height: height)
                XCTAssertEqual(shift.x, x, "\(width) \(x) \(y)")
                XCTAssertEqual(shift.y, y, "\(width) \(x) \(y)")
                XCTAssertLessThan(SkateEyes.moving(from: old, to: new, width: width, height: height, shift: shift).area, 0.02)
            }
        }
    }

    /// カメラが人を追いかけていても、人だけが「動いている所」になる
    func testAPersonIsMeasuredWhileTheCameraFollows() {
        let old = SkateSample.grid(width: 45, height: 80, x: 0, y: 0, person: (10, 30, 12, 30))
        let new = SkateSample.grid(width: 45, height: 80, x: 4, y: 0, person: (13, 31, 12, 30))
        let shift = SkateEyes.camera(from: old, to: new, width: 45, height: 80)
        XCTAssertEqual(shift.x, -4)
        let moved = SkateEyes.moving(from: old, to: new, width: 45, height: 80, shift: shift)
        XCTAssertGreaterThan(moved.area, 0.04)
        XCTAssertLessThan(moved.area, 0.2)
        XCTAssertLessThan(moved.sway, 0.4 * moved.area, "人の動きは、カメラのせいにしない")
    }

    /// 白い線や建物の輪郭は、カメラが 1 マスより小さく動いただけでも、明るさが大きく変わる。それは人の動きではない
    func testEdgesFlickerWhenTheCameraMovesALittle() {
        /// はっきりした模様(幅 7 マスの格子)を、x だけずらして撮った絵
        func board(_ x: Double) -> [Float] {
            func cover(_ position: Double) -> Double {
                // そのマスのうち、明るい方の割合
                let inside = (position / 14 - (position / 14).rounded(.down)) * 14
                return max(0, min(1, 7 - inside)) + max(0, inside - 13)
            }
            return (0..<(45 * 80)).map { i in
                let light = cover(Double(i % 45) + x)
                let isOdd = (i / 45) / 7 % 2 == 1
                return Float(40 + 170 * (isOdd ? 1 - light : light))
            }
        }
        for step in [0.35, 0.5, 0.65] {
            let shift = SkateEyes.camera(from: board(0), to: board(step), width: 45, height: 80)
            let moved = SkateEyes.moving(from: board(0), to: board(step), width: 45, height: 80, shift: shift)
            XCTAssertGreaterThan(moved.area, 0.05, "\(step)")
            XCTAssertGreaterThan(moved.sway, 0.9 * moved.area, "\(step)")
        }
        // メーターも、広い方のコマの値をそのまま覚える
        let meter = SkateEyes.Meter(seconds: 1)
        for k in 0..<12 { meter.add(grid: board(0.5 * Double(k)), width: 45, height: 80, sharp: 900, at: Double(k) / 12) }
        XCTAssertGreaterThan(meter.looks.map(\.sway).max() ?? 0, 0.05)
        XCTAssertTrue(meter.looks.allSatisfy { $0.sway <= $0.area })
    }

    /// 滑り終わって、カメラを元の所へ戻しただけの動きは、技にも場面にもしない。そのとき話し始めた声も、着地の音と間違えない
    func testMovingTheCameraBackIsNotATrick() throws {
        var looks = SkateSample.looks(seconds: 40, near: [(8, 1.0, 0.2), (13, 0.9, 0.2), (28, 1.0, 0.2)])
        let reference = SkateEyes.reference(of: [looks])
        let voice = SkateSound.Try(pop: 12.4, landing: 13.2, score: 0.56, made: 0.9)
        let run = SkateSound.Try(pop: 7.8, landing: 8.3, score: 0.6, made: 0.9)
        XCTAssertEqual(SkateFinder.find(looks: looks, reference: reference, sounds: [run, voice]).tries.count, 3, "人が動いていれば、技")
        for i in Int(10.5 * SkateEyes.fps)..<Int(16 * SkateEyes.fps) { looks[i].sway = 0.8 * looks[i].area }
        let passes = SkateEyes.passes(in: looks, reference: reference)
        XCTAssertEqual(passes.map(\.isCamera), [false, true, false], "\(passes)")
        let found = SkateFinder.find(looks: looks, reference: reference, sounds: [run, voice])
        XCTAssertEqual(found.tries.count, 2, "\(found.tries)")
        XCTAssertEqual(found.tries.first?.landing, 8.3)
        XCTAssertGreaterThan(try XCTUnwrap(found.tries.last).pop, 26)
        XCTAssertTrue(found.scenes.allSatisfy { $0.score <= SkatePlan.spare })
        // 音の技がどれも絵で確かめられない素材では、音も残す
        XCTAssertEqual(SkateFinder.find(looks: looks, reference: reference, sounds: [voice]).tries.filter { !$0.isRough }.count, 1)
    }

    /// 人が小さく写り、カメラもずっと動く動画では、本当の技でも、カメラで説明できる割合が大きい。ほかの回と比べて決める
    func testSmallRidersInAShakyTakeAreKept() {
        var looks = SkateSample.looks(seconds: 40, near: [(6, 1.0, 0.2), (12, 0.8, 0.12), (22, 1.0, 0.18), (33, 1.0, 0.2)])
        for (i, share) in zip([6.0, 12, 22, 33], [0.62, 0.85, 0.68, 0.6]) {
            for k in Int((i - 2.5) * SkateEyes.fps)..<Int((i + 2.5) * SkateEyes.fps) { looks[k].sway = share * looks[k].area }
        }
        let found = passes(looks)
        XCTAssertEqual(found.map(\.isCamera), [false, true, false, false], "\(found)")
        // 1 回だけの短い動画では、比べる相手がいない。ほとんど全部がカメラの動きのときだけ、外す
        for (share, isCamera) in [(0.7, false), (0.9, true)] {
            var one = SkateSample.looks(seconds: 6, near: [(3, 0.8, 0.2)])
            for k in one.indices { one[k].sway = share * one[k].area }
            XCTAssertEqual(passes(one).map(\.isCamera), [isCamera], "\(share)")
        }
    }

    func testMeterKeepsOneValuePerSlot() {
        let meter = SkateEyes.Meter(seconds: 2)
        for i in 0..<48 {
            meter.add(grid: SkateSample.grid(width: 45, height: 80, x: Double(i) * 0.5, y: 0), width: 45, height: 80, sharp: 500, at: Double(i) / 24)
        }
        let looks = meter.looks
        XCTAssertEqual(looks.count, 24)
        for look in looks {
            // 薄い絵は、濃さの分だけピントの値を戻す(6.25 倍まで)
            XCTAssertEqual(look.sharp, looks[0].sharp, accuracy: 0.01)
            XCTAssertGreaterThanOrEqual(look.sharp, 500)
            XCTAssertLessThanOrEqual(look.sharp, 3_125)
            XCTAssertLessThan(look.area, 0.03)
            XCTAssertLessThan(look.speed, 0.06)
        }
        XCTAssertTrue(SkateEyes.Meter(seconds: 2).looks.isEmpty)
    }

    /// 夜に撮った薄い絵でも、明るい絵と同じように、滑っている人とピントが分かる
    func testAPaleTakeIsReadLikeABrightOne() {
        func looks(contrast: Float) -> [SkateEyes.Look] {
            let meter = SkateEyes.Meter(seconds: 4)
            for k in 0..<48 {
                let time = Double(k) / SkateEyes.fps
                let person: (x: Int, y: Int, width: Int, height: Int)? = (12..<36).contains(k) ? (x: 2 * (k - 12) - 2, y: 30, width: 12, height: 36) : nil
                let grid = SkateSample.grid(width: 45, height: 80, x: 0.4 * Double(k), y: 0, person: person).map { 128 + ($0 - 128) * contrast }
                meter.add(grid: grid, width: 45, height: 80, sharp: 900 * Double(contrast * contrast), at: time)
            }
            return meter.looks
        }
        let bright = looks(contrast: 1.35)
        let pale = looks(contrast: 0.45)
        XCTAssertEqual(bright.count, pale.count)
        func area(_ list: [SkateEyes.Look], _ range: Range<Int>) -> Double { list[range].map(\.area).reduce(0, +) / Double(range.count) }
        XCTAssertGreaterThan(area(bright, 14..<34), 0.012)
        XCTAssertGreaterThan(area(pale, 14..<34), 0.7 * area(bright, 14..<34))
        XCTAssertLessThan(area(pale, 38..<47), 0.004)
        // 明るい素材とまざっても、ぼけていることにはならない
        let reference = SkateEyes.reference(of: [bright, pale])
        XCTAssertGreaterThan(pale[20].sharp, 0.45 * reference.sharp)
    }

    /// 待っている間・カメラを振っている間は数えず、滑っている 3 回だけを見つける
    func testFindsEverySkaterInOneTake() {
        let looks = SkateSample.looks(seconds: 44, near: [(6, 1.0, 0.2), (18, 0.8, 0.12), (36, 1.3, 0.25)],
                                      pans: [9.5...10.3, 24...25.5])
        let found = passes(looks)
        XCTAssertEqual(found.count, 3, "\(found)")
        for (pass, center) in zip(found, [6.0, 18, 36]) {
            XCTAssertLessThan(pass.start, center - 0.3)
            XCTAssertGreaterThan(pass.end, center + 0.3)
            XCTAssertLessThan(pass.end - pass.start, 5)
            XCTAssertLessThanOrEqual(pass.start, pass.coreStart + 0.001)
            XCTAssertGreaterThan(pass.score, 0.35)
        }
        XCTAssertGreaterThan(found[2].score, found[1].score)
    }

    /// 遠くで小さく滑っている人(画面の高さの 1〜2 割)も、見つける
    func testFarRidersAreFound() {
        let looks = SkateSample.looks(seconds: 44, near: [(6, 1.0, 0.014), (18, 0.9, 0.012), (36, 1.3, 0.016)], base: 0.001)
        let found = SkateFinder.find(looks: looks, reference: SkateEyes.reference(of: [looks]), sounds: [])
        XCTAssertEqual(found.tries.count, 3, "\(found.tries)")
        // それより小さな揺れだけなら、何も見つからない
        let still = SkateSample.looks(seconds: 44, near: [(6, 1.0, 0.005), (18, 0.9, 0.004)], base: 0.001)
        XCTAssertTrue(SkateFinder.find(looks: still, reference: SkateEyes.reference(of: [still]), sounds: []).tries.isEmpty)
        // 話している人の身ぶりは、遠くで滑っている人ではない
        let talk = SkateSample.looks(seconds: 44, near: [(6, 1.0, 0.014), (18, 0.9, 0.012)], base: 0.001)
        XCTAssertFalse(SkateFinder.find(looks: talk, reference: SkateEyes.reference(of: [talk]), sounds: []).tries.isEmpty)
        XCTAssertTrue(SkateFinder.find(looks: talk, reference: SkateEyes.reference(of: [talk], isTalk: true), sounds: []).tries.isEmpty)
        // 近くで滑っていれば、話している動画でも見つける
        let near = SkateSample.looks(seconds: 44, near: [(6, 1.0, 0.2), (18, 0.9, 0.2)])
        XCTAssertEqual(SkateFinder.find(looks: near, reference: SkateEyes.reference(of: [near], isTalk: true), sounds: []).tries.count, 2)
    }

    func testWaitingAloneGivesNothing() {
        XCTAssertTrue(passes(SkateSample.looks(seconds: 30, near: [])).isEmpty)
        XCTAssertTrue(passes([]).isEmpty)
        XCTAssertTrue(passes([SkateEyes.Look](repeating: .init(), count: 100)).isEmpty)
    }

    /// 後ろから追いかけて撮った動画は、6 秒ごとに 1 か所
    func testAFollowingCameraGivesOneSceneEverySixSeconds() {
        let found = passes(SkateSample.looks(seconds: 24, near: [], base: 0.3))
        XCTAssertEqual(found.count, 4)
        for pass in found {
            XCTAssertGreaterThanOrEqual(pass.start, 0)
            XCTAssertLessThanOrEqual(pass.end, 24)
            XCTAssertGreaterThanOrEqual(pass.score, SkateFinder.clearEnough)
        }
        // 途中でカメラが揺れても、追いかけて撮った動画のまま
        var shaken = SkateSample.looks(seconds: 24, near: [(10, 0.8, 0.35)], base: 0.12)
        for i in shaken.indices { shaken[i].sway = 0.9 * shaken[i].area }
        let mixed = passes(shaken)
        XCTAssertTrue(mixed.contains(where: \.isCamera), "\(mixed)")
        XCTAssertEqual(mixed.filter(\.isRide).count, 4, "\(mixed)")
        XCTAssertFalse(SkateFinder.find(looks: shaken, reference: SkateEyes.reference(of: [shaken]), sounds: []).tries.isEmpty)
        // 待っているだけの動画でカメラを動かしても、何も見つからない
        var waiting = SkateSample.looks(seconds: 24, near: [(10, 0.8, 0.2)])
        for i in waiting.indices { waiting[i].sway = 0.9 * waiting[i].area }
        XCTAssertTrue(passes(waiting).allSatisfy(\.isCamera))
        XCTAssertTrue(SkateFinder.find(looks: waiting, reference: SkateEyes.reference(of: [waiting]), sounds: []).tries.isEmpty)
    }

    /// 技 1 つだけの短い動画でも、滑っている間を全部見つける(短い動画は、技だけでいっぱいになる)
    func testShortClipsFullOfOneTrickAreRead() {
        func even(_ first: Double, _ last: Double, _ size: Double) -> [(center: Double, width: Double, size: Double)] {
            stride(from: first, through: last + 0.01, by: 0.5).map { (center: $0, width: 0.45, size: size) }
        }
        let seconds = [4.0, 3.5, 4.5]
        let runs = [even(0.8, 3.3, 0.13), even(0.8, 2.8, 0.13), even(0.9, 3.9, 0.12)]
        let takes = seconds.indices.map { SkateSample.looks(seconds: seconds[$0], near: runs[$0], seed: UInt64(20 + $0)) }
        let together = SkateEyes.reference(of: takes)
        for (k, looks) in takes.enumerated() {
            for reference in [together, SkateEyes.reference(of: [looks])] {
                let found = SkateEyes.passes(in: looks, reference: reference)
                XCTAssertEqual(found.count, 1, "\(k)")
                XCTAssertGreaterThan(found.first?.score ?? 0, 0.8, "\(k)")
                XCTAssertGreaterThan((found.first?.end ?? 0) - (found.first?.start ?? 0), seconds[k] - 1.35, "\(k)")
            }
        }
        // 後ろから追いかけて撮った短い動画は、ずっと動いていても、いちばん動いた所だけにする
        let follow = SkateSample.looks(seconds: 8, near: [(4, 0.8, 0.2)], base: 0.3)
        let rides = SkateEyes.passes(in: follow, reference: SkateEyes.reference(of: [follow]))
        XCTAssertEqual(rides.count, 1)
        XCTAssertLessThan((rides.first?.end ?? 8) - (rides.first?.start ?? 0), 4)
    }

    /// 動きの始まりと、おさまる所
    func testMomentsOfTheMovement() {
        let values: [Double] = [0, 0, 1, 1, 4, 4, 1, 1, 0, 0]
        let end = Double(values.count) / SkateEyes.fps
        XCTAssertEqual(SkateEyes.moment(0.2, in: values, from: 0, to: end), 5 / SkateEyes.fps, accuracy: 0.001)
        XCTAssertEqual(SkateEyes.moment(0.85, in: values, from: 0, to: end), 7 / SkateEyes.fps, accuracy: 0.001)
        XCTAssertEqual(SkateEyes.moment(0.85, in: values, from: 0.2, to: 0.2), 0.2)
        XCTAssertEqual(SkateEyes.moment(0.85, in: [], from: 0, to: 3), 0)
    }

    /// 見えている範囲の端が、カメラを振ってぼけた所にかかっていたら、はっきり写る所まで縮める
    func testBlurredEndsAreLeftOut() throws {
        let looks = SkateSample.looks(seconds: 30, near: [(8, 1.2, 0.25), (20, 1.2, 0.25)], pans: [5.6...6.4, 9.8...10.6])
        let reference = SkateEyes.reference(of: [looks])
        let found = SkateFinder.find(looks: looks, reference: reference, sounds: [])
        XCTAssertEqual(found.tries.count, 2, "\(found.tries)")
        let first = try XCTUnwrap(found.tries.first)
        let from = try XCTUnwrap(first.seenFrom)
        let to = try XCTUnwrap(first.seenTo)
        XCTAssertGreaterThan(from, 6.3)
        XCTAssertLessThan(to, 9.9)
        XCTAssertGreaterThan(from - first.clearBefore, 6.3)
        XCTAssertLessThan(to + first.clearAfter, 9.9)
        XCTAssertLessThan(from, first.pop)
        XCTAssertGreaterThan(to, first.landing)
        // 振っていない方は、広く使える
        XCTAssertGreaterThan(found.tries[1].clearBefore, 0.7)
        let source = SkatePlan.Source(clip: 0, start: 0, end: 30, speed: 1, tries: found.tries, scenes: [], canSlow: true, frameRate: 60)
        for wish in [SkatePlan.Wish(length: 20), .init(length: 12, isExact: true), .init(length: 9)] {
            for shot in SkatePlan.shots(from: [source], wish: wish) where shot.role != .detail && shot.start < 11 {
                XCTAssertGreaterThan(shot.start, 6.2, "\(wish.length)")
                XCTAssertLessThan(shot.end, 10, "\(wish.length)")
            }
        }
    }

    func testSoundAndPictureAreJoined() throws {
        let looks = SkateSample.looks(seconds: 40, near: [(8, 1.0, 0.2), (24, 1.0, 0.2)], pans: [33.8...35.2])
        let sounds = [SkateSound.Try(pop: 7.8, landing: 8.3, score: 0.5, made: 0.9), SkateSound.Try(pop: 34, landing: 34.5, score: 0.5, made: 0.9)]
        let found = SkateFinder.find(looks: looks, reference: SkateEyes.reference(of: [looks]), sounds: sounds)
        XCTAssertEqual(found.tries.count, 3)
        // 音と絵の両方で分かった技は、着地の時刻は音から、見えている範囲は絵から
        XCTAssertEqual(found.tries[0].landing, 8.3)
        XCTAssertEqual(found.tries[0].made, 0.9)
        XCTAssertGreaterThan(found.tries[0].score, 0.7)
        XCTAssertLessThan(try XCTUnwrap(found.tries[0].seenFrom), 7.5)
        // 絵だけの技は、決まったかを決めつけない
        XCTAssertEqual(found.tries[1].made, 0.5)
        XCTAssertGreaterThan(found.tries[1].pop, 22)
        XCTAssertLessThan(found.tries[1].landing, 26)
        // カメラを大きく振っていて、絵では分からない所の技は、点を下げて残す
        XCTAssertEqual(found.tries[2].score, 0.35, accuracy: 0.001)
        XCTAssertNil(found.tries[2].seenFrom)
        XCTAssertEqual(found.tries.map(\.isLast), [false, false, true])
        XCTAssertEqual(found.tries.map(\.isRough), [false, true, false], "弾く所と着地がおおよそなのは、絵だけの技")
    }

    /// 滑り終わったあとの歓声や、話し始めの声を、技と間違えない(前は、だれもいない場面が混ざった)
    func testVoicesAfterARunAreNotTricks() {
        let looks = SkateSample.looks(seconds: 40, near: [(8, 1.0, 0.2), (24, 1.0, 0.2)])
        let reference = SkateEyes.reference(of: [looks])
        let runs = [SkateSound.Try(pop: 7.8, landing: 8.3, score: 0.6, made: 0.9), SkateSound.Try(pop: 23.8, landing: 24.3, score: 0.6, made: 0.9)]
        // 1 つ目は、滑った所のすぐあと
        let voices = [SkateSound.Try(pop: 10.2, landing: 11, score: 0.56, made: 0.8), SkateSound.Try(pop: 33, landing: 33.6, score: 0.7, made: 0.8)]
        let sounds = (runs + voices).sorted { $0.pop < $1.pop }
        XCTAssertEqual(SkateFinder.find(looks: looks, reference: reference, sounds: sounds).tries.map(\.landing), [8.3, 24.3])
        // 人が遠くて、どの技も絵では確かめられない素材では、音を信じる
        let far = SkateSample.looks(seconds: 40, near: [])
        XCTAssertEqual(SkateEyes.heard(sounds, looks: far, reference: reference), sounds)
        XCTAssertEqual(SkateFinder.find(looks: far, reference: reference, sounds: sounds).tries.count, 4)
    }

    /// 滑り終わって画面の端へ出ていく所を、別の場面として使わない(前は、人が消えて、だれもいなくなる場面が混ざった)
    func testRidingOutIsNotASceneOfItsOwn() throws {
        // 8 秒の所を滑って、そのまま弱い動きが続く。28 秒の所には、離れた弱い動き
        let looks = SkateSample.looks(seconds: 40, near: [(8, 2.2, 0.2), (12.8, 1.2, 0.064), (28, 1.2, 0.064)])
        let reference = SkateEyes.reference(of: [looks])
        let weak = SkateEyes.passes(in: looks, reference: reference).filter { $0.score < SkateFinder.clearEnough }
        XCTAssertEqual(weak.count, 2, "\(weak)")
        let found = SkateFinder.find(looks: looks, reference: reference, sounds: [])
        XCTAssertEqual(found.tries.count, 1)
        let scenes = found.scenes.filter { $0.score > SkatePlan.spare }
        XCTAssertEqual(scenes.count, 1, "\(scenes)")
        XCTAssertGreaterThan(try XCTUnwrap(scenes.first).start, 25)
    }

    /// 音で分かった技のすぐあとの、何も聞こえない動き(カメラを戻している所など)は、技にしない。離れた所の動きは、技かもしれない
    func testSilentMovementNextToAHeardTrickIsNotATrick() throws {
        let looks = SkateSample.looks(seconds: 40, near: [(8, 0.8, 0.2), (11, 0.5, 0.2), (28, 0.9, 0.2)])
        let reference = SkateEyes.reference(of: [looks])
        let passes = SkateEyes.passes(in: looks, reference: reference)
        XCTAssertEqual(passes.count, 3, "\(passes)")
        let gap = passes[1].start - passes[0].end
        XCTAssertGreaterThan(gap, 0.45)
        let sound = SkateSound.Try(pop: 7.8, landing: 8.3, score: 0.6, made: 0.9)
        XCTAssertEqual(SkateFinder.find(looks: looks, reference: reference, sounds: [sound]).tries.count, 3, "離れていれば、別の技")
        // すぐあとに続く動き
        let close = SkateSample.looks(seconds: 40, near: [(8, 0.8, 0.2), (10, 0.5, 0.2), (28, 0.9, 0.2)], pans: [9.2...9.4])
        let both = SkateEyes.reference(of: [close])
        let parts = SkateEyes.passes(in: close, reference: both)
        XCTAssertEqual(parts.count, 3, "\(parts)")
        XCTAssertLessThan(parts[1].start - parts[0].end, 0.45)
        XCTAssertEqual(SkateFinder.find(looks: close, reference: both, sounds: [sound]).tries.map(\.isRough), [false, true])
        XCTAssertEqual(SkateFinder.find(looks: close, reference: both, sounds: []).tries.count, 3, "音が分からなければ、どちらも残す")
    }

    /// ほかの技の音がはっきり聞こえるのに、何も聞こえない弱い動き(離れた所でカメラを戻しただけ など)は、技にしない
    func testSilentWeakMovementIsNotATrickWhenOthersAreHeard() {
        let looks = SkateSample.looks(seconds: 40, near: [(8, 1.0, 0.2), (20, 1.0, 0.2), (32, 1.0, 0.1)])
        let reference = SkateEyes.reference(of: [looks])
        let passes = SkateEyes.passes(in: looks, reference: reference)
        XCTAssertEqual(passes.count, 3, "\(passes)")
        XCTAssertGreaterThan(passes[2].score, SkateFinder.clearEnough)
        XCTAssertLessThan(passes[2].score, SkateFinder.clearAlone)
        let sounds = [SkateSound.Try(pop: 7.8, landing: 8.3, score: 0.6, made: 0.9), SkateSound.Try(pop: 19.8, landing: 20.3, score: 0.6, made: 0.9)]
        func count(_ looks: [SkateEyes.Look], _ sounds: [SkateSound.Try]) -> Int {
            SkateFinder.find(looks: looks, reference: SkateEyes.reference(of: [looks]), sounds: sounds).tries.count
        }
        XCTAssertEqual(count(looks, sounds), 2)
        // 音の聞こえにくい素材では、弱い動きも残す
        XCTAssertEqual(count(looks, [sounds[0]]), 3)
        XCTAssertEqual(count(looks, []), 3)
        // はっきりした動きは、音が無くても残す
        XCTAssertEqual(count(SkateSample.looks(seconds: 40, near: [(8, 1.0, 0.2), (20, 1.0, 0.2), (32, 1.0, 0.2)]), sounds), 3)
    }

    /// 弱い音(会場の曲の太鼓・足音かもしれない)は、滑っている人が見えているときだけ、技にする
    func testAWeakSoundNeedsAVisibleRider() throws {
        let looks = SkateSample.looks(seconds: 20, near: [(8, 0.8, 0.2)])
        let reference = SkateEyes.reference(of: [looks])
        let pass = try XCTUnwrap(SkateEyes.passes(in: looks, reference: reference).first)
        func tries(_ landing: Double, _ score: Double) -> [SkateSound.Try] {
            SkateFinder.find(looks: looks, reference: reference, sounds: [.init(pop: landing - 0.4, landing: landing, score: score, made: 0.8)]).tries
        }
        // 滑ってくる直前の弱い音: 絵で見つけた技の方を使う
        XCTAssertEqual(tries(pass.start - 0.2, 0.32).map(\.isRough), [true])
        XCTAssertEqual(tries(pass.start - 0.2, 0.6).map(\.isRough), [false], "はっきりした音は、少しずれていてもよい")
        // 滑っている間の弱い音は、技の時刻として使う
        XCTAssertEqual(tries(8.1, 0.32).map(\.isRough), [false])
        // だれも見えない所の音
        XCTAssertEqual(tries(15, 0.32).map(\.isRough), [true])
        XCTAssertEqual(tries(15, 0.6).count, 2)
        // 追いかけて撮った動画では、人がずっと見えているので、弱い音も使う
        let ride = SkateSample.looks(seconds: 8, near: [(4, 0.8, 0.12)], base: 0.16)
        let sound = SkateSound.Try(pop: 6.9, landing: 7.4, score: 0.32, made: 0.5)
        XCTAssertEqual(SkateFinder.find(looks: ride, reference: SkateEyes.reference(of: [ride]), sounds: [sound]).tries.map(\.isRough), [true, false])
    }

    /// 絵が読めないときは、音だけで決める
    func testWithoutPicturesTheSoundDecides() {
        let sounds = [SkateSound.Try(pop: 2, landing: 2.5, score: 0.5, made: 0.9)]
        let found = SkateFinder.find(looks: [], reference: SkateEyes.reference(of: [[]]), sounds: sounds)
        XCTAssertEqual(found.tries, sounds)
        XCTAssertTrue(found.scenes.isEmpty)
    }
}

/// 見つけた場面を並べる
final class SkatePlanTests: XCTestCase {
    private typealias Try = SkateSound.Try

    /// 音から見つけた技のある素材(quiet: 絵には、技のまわりだけ人が見えている)
    private func source(_ clip: Int, _ seconds: Double, _ tries: [Try], scenes: [SkatePlan.Scene] = [], seen: Bool = false,
                        speed: Double = 1, frameRate: Double = 30) -> SkatePlan.Source {
        var tries = tries
        if seen {
            for i in tries.indices {
                tries[i].seenFrom = tries[i].pop - 1.2
                tries[i].seenTo = tries[i].landing + 1.0
                tries[i].isRough = tries[i].made == 0.5
            }
        }
        return SkatePlan.Source(clip: clip, start: 0, end: seconds, speed: speed, tries: tries, scenes: scenes, frameRate: frameRate)
    }

    private func item(_ pop: Double, _ made: Double = 0.9, score: Double = 0.6, length: Double = 0.5) -> Try {
        Try(pop: pop, landing: pop + length, score: score, made: made)
    }

    /// いろいろな素材
    private var samples: [[SkatePlan.Source]] {
        let shorts = (0..<8).map { k in source(k, 7, [item(3, k == 5 ? 0.95 : k % 3 == 0 ? 0.1 : 0.8, score: 0.4 + 0.05 * Double(k))],
                                               scenes: [.init(start: 0.2, end: 1.6, score: 0.5)]) }
        let takes = [
            source(0, 60, (0..<6).map { item(5 + 9 * Double($0), $0 == 5 ? 0.9 : 0.5, score: 0.5 + 0.07 * Double($0)) },
                   scenes: [.init(start: 0.5, end: 2.5, score: 0.6), .init(start: 8.6, end: 11, score: 0.4)], seen: true),
            source(1, 45, (0..<4).map { item(6 + 10 * Double($0), 0.5, score: 0.85) }, seen: true, frameRate: 60)
        ]
        let failures = [source(0, 30, (0..<4).map { item(4 + 7 * Double($0), 0.1) }, scenes: [.init(start: 0, end: 2, score: 0.5), .init(start: 26.8, end: 30, score: 0.5)])]
        let one = [source(0, 9, [item(4, 0.5)])]
        let fast = [source(0, 40, (0..<4).map { item(5 + 8 * Double($0)) }, speed: 2), source(1, 20, [item(6), item(14)], speed: 0.5)]
        return [shorts, takes, failures, one, fast]
    }

    /// 技の途中では、決して切らない。同じ所を 2 回見せるのは、スローだけ
    func testNoTrickIsCut() {
        for (s, sources) in samples.enumerated() {
            for (length, isExact, tempo, period) in [(40.0, false, 1.0, 0.5), (30, true, 1, 0.469), (15, true, 0.7, 0.44), (60, true, 1.6, 0.61), (9, false, 1, 0.5)] {
                let wish = SkatePlan.Wish(length: length, isExact: isExact, tempo: tempo, period: period, origin: 0.13)
                let shots = SkatePlan.shots(from: sources, wish: wish)
                let name = "\(s) \(length)"
                XCTAssertFalse(shots.isEmpty, name)
                for shot in shots {
                    let source = sources.first { $0.clip == shot.clip }!
                    XCTAssertGreaterThanOrEqual(shot.start, source.start - 0.001, name)
                    XCTAssertLessThanOrEqual(shot.end, source.end + 0.001, name)
                    XCTAssertGreaterThan(shot.end - shot.start, 0.2, name)
                    for item in source.tries where item.pop < shot.end - 0.001 && item.landing > shot.start + 0.001 {
                        XCTAssertLessThanOrEqual(shot.start, item.pop + 0.001, "\(name) \(shot) \(item)")
                        XCTAssertGreaterThanOrEqual(shot.end, item.landing + 0.1, "\(name) \(shot) \(item)")
                    }
                }
                let plain = shots.filter { $0.role != .replay }.sorted { ($0.clip, $0.start) < ($1.clip, $1.start) }
                for (a, b) in zip(plain, plain.dropFirst()) where a.clip == b.clip {
                    XCTAssertLessThanOrEqual(a.end, b.start + 0.001, "\(name) \(a) \(b)")
                }
            }
        }
    }

    /// 絵で見つけた技は、滑り去る所まで見せる。拍に合わせるために、着地のすぐあとで切らない
    func testATrickFoundByThePictureIsShownToItsEnd() {
        var tries: [Try] = []
        var scenes: [SkatePlan.Scene] = []
        for k in 0..<6 {
            let start = 9 * Double(k)
            var trick = item(5 + start, k == 5 ? 0.9 : 0.5, score: 0.5 + 0.05 * Double(k), length: 0.6)
            trick.seenFrom = 3.5 + start
            trick.seenTo = 6.1 + start
            tries.append(trick)
            // すぐ後ろに、短い場面にしたい所がある
            scenes.append(.init(start: 6.55 + start, end: 8.6 + start, score: 0.5))
        }
        let sources = [source(0, 56, tries, scenes: scenes, frameRate: 60)]
        for length in [15.0, 20, 30, 40] {
            for tempo in [0.7, 1, 1.3] {
                for period in [0.4, 0.44, 0.469, 0.5, 0.5454, 0.61, 0.66] {
                    for isExact in [false, true] {
                        let wish = SkatePlan.Wish(length: length, isExact: isExact, tempo: tempo, period: period, origin: 0.13)
                        for shot in SkatePlan.shots(from: sources, wish: wish) where shot.role != .replay {
                            guard let landing = shot.landing else { continue }
                            XCTAssertGreaterThanOrEqual(shot.end - landing, 0.599, "\(length) \(tempo) \(period) \(isExact): \(shot)")
                        }
                    }
                }
            }
        }
    }

    /// 絵から見つけた着地は、本当の着地より早いことがある。動きがおさまる所まで見せる
    func testAPictureTrickIsShownUntilItSettles() {
        func trick(_ start: Double, settles: Double?) -> Try {
            var found = Try(pop: 4 + start, landing: 4.7 + start, score: 0.7, made: 0.5)
            found.seenFrom = 2.4 + start
            found.seenTo = 6.8 + start
            found.movesFrom = settles == nil ? nil : 3.4 + start
            found.movesTo = settles.map { $0 + start }
            found.isRough = true
            return found
        }
        for speed in [1.0, 1.5] {
            for tempo in [0.75, 1] {
                func shots(_ settles: Double?) -> [SkatePlan.Shot] {
                    let take = source(0, 40, [0.0, 10, 20, 30].map { trick($0, settles: settles) }, speed: speed, frameRate: 60)
                    return SkatePlan.shots(from: [take], wish: .init(length: 14, tempo: tempo, period: 0.4))
                }
                let tricks = shots(5.7).filter { $0.role == .attempt || $0.role == .best }
                XCTAssertGreaterThanOrEqual(tricks.count, 2)
                for shot in tricks {
                    let start = (shot.start / 10).rounded(.down) * 10
                    XCTAssertLessThanOrEqual(shot.start - start, 3.45, "\(speed) \(tempo)")
                    XCTAssertGreaterThanOrEqual(shot.end - start, 5.65, "\(speed) \(tempo)")
                }
            }
        }
    }

    /// 最後の場面が素材の終わりまで来ていても、頼まれた長さにする(前は、0.1〜0.2 秒 足りないことがあった)
    func testTheAskedLengthIsMetAtTheEndOfAClip() {
        let days: [[(end: Double, pop: Double, score: Double)]] = [
            [(7, 2.3, 0.9), (4.9, 1.6, 0.57), (4.3, 2.6, 0.87)],
            [(4.2, 2.5, 0.81), (6.5, 2.8, 0.63), (6, 2.9, 0.5)],
            [(5.3, 2.1, 0.62), (4.1, 2, 0.55), (6.4, 4.7, 0.84), (5.9, 4, 0.53)],
            [(6.1, 3.9, 0.85), (6.6, 2.9, 0.64), (4.8, 1.8, 0.75), (6.9, 5.2, 0.71)]
        ]
        for (d, day) in days.enumerated() {
            let takes = day.enumerated().map { k, clip -> SkatePlan.Source in
                var found = Try(pop: clip.pop, landing: clip.pop + 0.5, score: clip.score, made: 0.9)
                found.seenFrom = max(0, clip.pop - 1.4)
                found.seenTo = min(clip.end, clip.pop + 1.6)
                found.clearBefore = 0.4
                found.clearAfter = 0.4
                return source(k, clip.end, [found], frameRate: 60)
            }
            let shots = SkatePlan.shots(from: takes, wish: .init(length: 10, isExact: true, tempo: 0.75, period: 0.469))
            XCTAssertEqual(SkatePlan.length(of: shots, sources: takes), 10, accuracy: 0.02, "\(d)")
            for shot in shots {
                XCTAssertGreaterThanOrEqual(shot.start, 0, "\(d)")
                XCTAssertLessThanOrEqual(shot.end, day[shot.clip].end + 0.001, "\(d)")
            }
        }
    }

    /// 素材より長い動画を頼まれても、同じ所を 2 回は見せない(スローでもう一度見せる所のほかは)
    func testNoPlaceIsShownTwice() {
        let single = [source(0, 10.03, [item(8.37, length: 0.87)], scenes: [.init(start: 0.4, end: 6.9, score: 0.5)])]
        let pair = [source(0, 14.2, [item(3.1), item(9.7)], scenes: [.init(start: 5.2, end: 8.4, score: 0.4)]), source(1, 6.4, [item(2.6)])]
        var tried = 0
        for sources in [single, pair] {
            for length in [12.0, 20, 60, 180] {
                for tempo in [0.75, 1, 1.35] {
                    for period in stride(from: 0.33, through: 0.71, by: 0.0211) {
                        let wish = SkatePlan.Wish(length: length, isExact: true, tempo: tempo, period: period, origin: 0.05)
                        let shots = SkatePlan.shots(from: sources, wish: wish).filter { $0.role != .replay }
                        for (k, shot) in shots.enumerated() {
                            for other in shots[(k + 1)...] where other.clip == shot.clip {
                                let shared = min(shot.end, other.end) - max(shot.start, other.start)
                                XCTAssertLessThan(shared, 0.05, "\(length) 秒 \(tempo) \(period): \(shot) と \(other)")
                            }
                        }
                        tried += 1
                    }
                }
            }
        }
        XCTAssertGreaterThan(tried, 400)
    }

    /// 長い技が入らない短い動画にも、余った長さに入る短い技は入れる
    func testShortTricksFillAShortMovie() {
        let runs: [Try] = [item(5, 0, score: 0.9), item(14, 0.5, score: 0.95, length: 1.8), item(24, 0.5, score: 0.9, length: 1.8),
                           item(34, 0.5, score: 0.45, length: 0.3), item(44, 1, score: 0.9, length: 0.6)]
        let take = [source(0, 60, runs, seen: true)]
        for isExact in [false, true] {
            for tempo in [0.75, 1] {
                for period in [0.469, 0.5128, 0.6] {
                    let shots = SkatePlan.shots(from: take, wish: .init(length: 13, isExact: isExact, tempo: tempo, period: period))
                    let shown = runs.filter { run in shots.contains { $0.role != .replay && $0.start <= run.pop && $0.end >= run.landing } }
                    XCTAssertEqual(shown.count, 4, "\(isExact) \(tempo) \(period)")
                }
            }
        }
    }

    /// 「テンポよく」なら、技の終わりは残したまま、1 場面が短くなる
    func testABriskTempoShortensTheScenes() {
        func pace(_ tempo: Double, _ period: Double) -> Double {
            var total = 0.0
            var count = 0
            for sources in [samples[0], samples[1]] {
                let shots = SkatePlan.shots(from: sources, wish: .init(length: 40, tempo: tempo, period: period, origin: 0.13))
                total += SkatePlan.length(of: shots, sources: sources)
                count += shots.count
            }
            return total / Double(max(1, count))
        }
        for period in [0.4, 0.469, 0.5128, 0.6] {
            let normal = pace(1, period)
            XCTAssertLessThan(pace(0.75, period), normal * 0.95, "\(period)")
            XCTAssertGreaterThan(pace(1.35, period), normal, "\(period)")
        }
        for (s, sources) in samples.enumerated() where s != 3 {
            for length in [15.0, 30] {
                let shots = SkatePlan.shots(from: sources, wish: .init(length: length, isExact: true, tempo: 0.75, period: 0.469))
                XCTAssertEqual(SkatePlan.length(of: shots, sources: sources), length, accuracy: 0.02, "\(s)")
            }
        }
    }

    /// 頼まれた長さに足りないときは、だれもいない場面を足す前に、滑っている人が見えている所を長めに見せる
    func testEmptyScenesAreTheLastResort() {
        func run(_ pop: Double, _ made: Double, _ score: Double, _ length: Double = 0.5) -> Try {
            var found = Try(pop: pop, landing: pop + length, score: score, made: made)
            found.seenFrom = pop - 1.6
            found.seenTo = pop + length + 1.2
            found.clearBefore = 0.5
            found.clearAfter = 0.6
            return found
        }
        let runs: [Try] = [run(5, 1, 0.83), run(13.2, 0, 0.97), run(22.1, 1, 0.85), run(30.2, 1, 0.92, 0.65)]
        let empty: [SkatePlan.Scene] = [.init(start: 0, end: 17, score: 0.08), .init(start: 17.5, end: 38, score: 0.08)]
        let take = [source(0, 38, runs, scenes: empty, frameRate: 60)]
        for length in [15.0, 18, 20] {
            for tempo in [0.75, 1] {
                for period in [0.469, 0.5128, 0.6] {
                    let shots = SkatePlan.shots(from: take, wish: .init(length: length, isExact: true, tempo: tempo, period: period))
                    let name = "\(length) \(tempo) \(period)"
                    XCTAssertEqual(SkatePlan.length(of: shots, sources: take), length, accuracy: 0.02, name)
                    XCTAssertFalse(shots.contains { $0.role == .detail }, name)
                }
            }
        }
    }

    /// 頼まれた長さは、素材が足りるかぎり、ちょうど
    func testAskedLengthIsExact() {
        for (s, sources) in samples.enumerated() where s != 3 {
            for length in [15.0, 20, 30] {
                let shots = SkatePlan.shots(from: sources, wish: .init(length: length, isExact: true, period: 0.5))
                XCTAssertEqual(SkatePlan.length(of: shots, sources: sources), length, accuracy: 0.02, "\(s)")
            }
        }
    }

    /// 長さを頼まれていなければ、目安の長さより長くせず、待ち時間でふくらませない
    func testWithoutAnAskedLengthNothingIsPadded() {
        let sources = [source(0, 120, [item(20, 0.5, score: 0.8), item(60, 0.5, score: 0.8), item(100, 0.5, score: 0.8)], seen: true)]
        let shots = SkatePlan.shots(from: sources, wish: .init(length: 40))
        let total = SkatePlan.length(of: shots, sources: sources)
        XCTAssertLessThan(total, 20)
        XCTAssertGreaterThan(total, 7)
        XCTAssertFalse(shots.contains { $0.role == .detail })
    }

    /// カットは拍の上(拍に合わせられない所は、技の終わりを優先する)
    func testCutsAreOnTheBeat() {
        let period = 0.469
        let sources = samples[1]
        let shots = SkatePlan.shots(from: sources, wish: .init(length: 40, period: period, origin: 0.2))
        var time = 0.0
        var onBeat = 0
        for shot in shots.dropLast() {
            time += SkatePlan.output(of: shot, sources: sources)
            let phase = ((time - 0.2) / period).rounded() * period + 0.2
            if abs(phase - time) < 0.02 { onBeat += 1 }
        }
        XCTAssertGreaterThanOrEqual(onBeat, shots.count - 3)
    }

    /// いちばんの技は最後。決まった技は、スローでもう一度
    func testTheBestTrickComesLast() throws {
        let sources = samples[0]
        let shots = SkatePlan.shots(from: sources, wish: .init(length: 40))
        let best = try XCTUnwrap(shots.firstIndex { $0.role == .best })
        XCTAssertEqual(shots[best].clip, 5)
        XCTAssertEqual(shots.last?.role, .replay)
        XCTAssertEqual(shots.last?.clip, 5)
        XCTAssertEqual(best, shots.count - 2)
        XCTAssertEqual(shots.first?.role, .opening)
        XCTAssertEqual(try XCTUnwrap(shots.last?.slow), 0.7, accuracy: 0.001)
    }

    /// スローの速さは、1 秒のコマ数で決める。コマの足りない動画では、スローにしない
    func testSlowMotionFollowsTheFrameRate() {
        func last(_ rate: Double) -> SkatePlan.Shot? {
            let sources = (0..<4).map { source($0, 8, [item(4, 0.9, score: 0.9, length: 0.45)], frameRate: rate) }
            return SkatePlan.shots(from: sources, wish: .init(length: 30)).last
        }
        XCTAssertEqual(last(240)?.slow, 0.35)
        XCTAssertEqual(last(60)?.slow, 0.5)
        XCTAssertEqual(last(30)?.slow, 0.7)
        XCTAssertNotEqual(last(24)?.role, .replay)
    }

    /// 決まったか分からない技は、はっきり写っているときだけスローにする。雪の上では、もう少しゆるく
    func testUnclearTricksAreSlowedOnlyWhenAsked() {
        let sources = (0..<4).map { source($0, 8, [item(4, 0.5, score: 0.45, length: 0.8)], seen: true, frameRate: 60) }
        XCTAssertFalse(SkatePlan.shots(from: sources, wish: .init(length: 30)).contains { $0.role == .replay })
        XCTAssertTrue(SkatePlan.shots(from: sources, wish: .init(length: 30, likesSlow: true)).contains { $0.role == .replay })
    }

    /// 頼まれた長さに足りないときは、だれもいない場面を足す前に、ほかの技もスローでもう一度見せる
    func testOtherTricksAreSlowedBeforeEmptyPlacesAreAdded() {
        let sources = [source(0, 44, [item(6, 0.5, score: 0.8), item(16, 0.1, score: 0.9), item(27, 0.5, score: 0.85), item(38, 0.9, score: 0.9)],
                              scenes: [.init(start: 0, end: 44, score: SkatePlan.spare)], seen: true, frameRate: 60)]
        let shots = SkatePlan.shots(from: sources, wish: .init(length: 30, isExact: true))
        XCTAssertEqual(SkatePlan.length(of: shots, sources: sources), 30, accuracy: 0.02)
        let slow = shots.indices.filter { shots[$0].role == .replay }
        XCTAssertEqual(slow.count, 2, "\(shots)")
        for i in slow {
            // 見せたばかりの技の、すぐあと
            XCTAssertEqual(shots[i].landing, shots[i - 1].landing)
            XCTAssertNotEqual(shots[i].landing ?? 0, 16.5, "転んだ所は、スローで見せない")
        }
        XCTAssertEqual(shots.last?.role, .replay)
        // 長さを頼まれていなければ、いちばんの技だけ
        XCTAssertEqual(SkatePlan.shots(from: sources, wish: .init(length: 40)).filter { $0.role == .replay }.count, 1)
        // スローにできない素材では、しない
        var still = sources
        still[0].canSlow = false
        XCTAssertFalse(SkatePlan.shots(from: still, wish: .init(length: 30, isExact: true)).contains { $0.role == .replay })
    }

    /// スローにも、技が全部入る(前は、見つけた動きのまん中の 1.5 秒だけで、着地の前に終わることがあった)
    func testTheSlowReplayShowsTheWholeTrick() throws {
        // 絵だけから見つけた技: 本当の着地は、動きのまん中より 1 秒ほどあとのことがある
        for length in [0.7, 1.2, 1.9] {
            let sources = [source(0, 44, [6.0, 16, 27, 38].map { item($0, 0.5, score: 0.85, length: length) }, seen: true, frameRate: 60)]
            for wish in [SkatePlan.Wish(length: 30, isExact: true), .init(length: 20), .init(length: 25, tempo: 0.75)] {
                let slow = SkatePlan.shots(from: sources, wish: wish).filter { $0.role == .replay }
                XCTAssertFalse(slow.isEmpty, "\(length) \(wish.length)")
                for shot in slow {
                    let middle = try XCTUnwrap(shot.landing) - length / 2
                    XCTAssertLessThan(shot.start, middle - 0.65, "\(length) \(wish.length)")
                    XCTAssertGreaterThan(shot.end, middle + 1.1, "\(length) \(wish.length)")
                }
            }
        }
        // 音で分かった技は、弾く少し前から着地の少しあとまで。長いグラインドでも切らない
        let grinds = [source(0, 44, [6.0, 16, 27, 38].map { item($0, 0.9, score: 0.85, length: 1.7) }, seen: true, frameRate: 60)]
        let shot = try XCTUnwrap(SkatePlan.shots(from: grinds, wish: .init(length: 30)).first { $0.role == .replay })
        XCTAssertLessThan(shot.start, try XCTUnwrap(shot.landing) - 1.7 - 0.3)
        XCTAssertGreaterThan(shot.end, try XCTUnwrap(shot.landing) + 0.3)
    }

    /// 最後に見せるのは、長く宙にいた技(絵でも見つけた技の長さも、音から分かる)
    func testTheLongestJumpIsTheBest() {
        let sources = [source(0, 40, [item(8, 0.9, length: 0.4), item(20, 0.9, length: 0.9), item(32, 0.9, length: 0.4)], seen: true),
                       source(1, 20, [item(10, 0.9, length: 0.4)], seen: true)]
        XCTAssertEqual(SkatePlan.shots(from: sources, wish: .init(length: 30)).first { $0.role == .best }?.landing, 20.9)
    }

    /// 転んでばかりの日は、転んだ所をスローで見せず、ほかの場面で終わる
    func testADayWithoutSuccessEndsCalmly() {
        let shots = SkatePlan.shots(from: samples[2], wish: .init(length: 40))
        XCTAssertFalse(shots.contains { $0.role == .replay })
        XCTAssertEqual(shots.last?.role, .closing)
    }

    /// 人が見えていない所は、足りないとき以外は見せない
    func testEmptyPlacesAreNotShown() {
        let sources = samples[1]
        for shot in SkatePlan.shots(from: sources, wish: .init(length: 45)) where shot.role == .attempt || shot.role == .best {
            let source = sources.first { $0.clip == shot.clip }!
            let item = source.tries.first { $0.pop >= shot.start && $0.landing <= shot.end }
            XCTAssertGreaterThan(shot.start, (item?.seenFrom ?? 0) - 0.9)
            XCTAssertLessThan(shot.end, (item?.seenTo ?? 0) + 0.9)
        }
    }

    func testAskedClipsAreUsed() {
        var wish = SkatePlan.Wish(length: 40)
        wish.bestClip = 2
        wish.openingClip = 6
        let shots = SkatePlan.shots(from: samples[0], wish: wish)
        XCTAssertEqual(shots.first?.clip, 6)
        XCTAssertEqual(shots.first { $0.role == .best }?.clip, 2)
    }

    func testNoTriesGiveNoPlan() {
        XCTAssertTrue(SkatePlan.shots(from: [source(0, 20, [])], wish: .init(length: 30)).isEmpty)
        XCTAssertTrue(SkatePlan.shots(from: [], wish: .init(length: 30)).isEmpty)
    }
}
