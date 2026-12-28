import XCTest
@testable import VideoEditor

/// Python の計算と同じ答えになるかを、手元で見比べるための出力
final class CompareTests: XCTestCase {
    func testPrint() {
        let bumps: [[(center: Double, width: Double, size: Double)]] = [
            [(6, 1.0, 0.2), (14.5, 0.8, 0.12), (23, 1.3, 0.25), (31, 0.5, 0.05)],
            [(3, 0.9, 0.3), (11, 1.6, 0.16), (19, 0.6, 0.22), (28, 1.1, 0.09), (40, 1.2, 0.28), (52, 2.0, 0.19)],
            [(5, 0.7, 0.18), (6.6, 0.7, 0.2), (16, 1.5, 0.21)]
        ]
        let pans: [[ClosedRange<Double>]] = [[9.5...10.3, 26...27.5], [6...7, 23...24.2, 45...46], [9...9.6]]
        let seconds = [36.0, 60, 22]
        var all: [[SkateEyes.Look]] = []
        for k in 0..<3 { all.append(SkateSample.looks(seconds: seconds[k], near: bumps[k], pans: pans[k], seed: UInt64(11 + k))) }
        let reference = SkateEyes.reference(of: all)
        print(String(format: "LAB REF %.2f %.5f", reference.sharp, reference.level))
        let sounds: [[SkateSound.Try]] = [
            [.init(pop: 6.1, landing: 6.55, score: 0.6, made: 0.9), .init(pop: 22.8, landing: 23.4, score: 0.7, made: 0.1)],
            [.init(pop: 33, landing: 33.6, score: 0.5, made: 0.8)], []
        ]
        var sources: [SkatePlan.Source] = []
        for k in 0..<3 {
            for pass in SkateEyes.passes(in: all[k], reference: reference) {
                print(String(format: "LAB PASS %d %.3f %.3f %.3f %.3f %.3f", k, pass.start, pass.end, pass.coreStart, pass.coreEnd, pass.score))
            }
            let found = SkateFinder.find(looks: all[k], reference: reference, sounds: sounds[k])
            for item in found.tries { print(String(format: "LAB TRY %d %.3f %.3f %.3f %.2f", k, item.pop, item.landing, item.score, item.made)) }
            for scene in found.scenes { print(String(format: "LAB SCENE %d %.3f %.3f %.3f", k, scene.start, scene.end, scene.score)) }
            sources.append(SkatePlan.Source(clip: k, start: 0, end: seconds[k], speed: k == 2 ? 1.25 : 1, tries: found.tries,
                                            scenes: found.scenes + [.init(start: 0.1, end: 0.9, score: 0.6)], frameRate: k == 1 ? 120 : 30))
        }
        let wishes: [(Double, Bool, Double, Double, Double)] = [(40, false, 1, 0.46875, 0), (30, true, 1, 0.5, 0.21), (15, true, 0.7, 0.44, 0.1), (60, true, 1, 0.46875, 0), (90, true, 1.3, 0.6, 0.3), (8, false, 1, 0.5, 0)]
        for (n, wish) in wishes.enumerated() {
            let shots = SkatePlan.shots(from: sources, wish: .init(length: wish.0, isExact: wish.1, tempo: wish.2, period: wish.3, origin: wish.4))
            for shot in shots { print(String(format: "LAB SHOT %d %d %.3f %.3f %.2f ", n, shot.clip, shot.start, shot.end, shot.slow) + shot.role.rawValue) }
        }
        for (n, contrast) in [Float(1.35), 0.45, 0.2].enumerated() {
            let meter = SkateEyes.Meter(seconds: 3)
            for k in 0..<36 {
                let person: (x: Int, y: Int, width: Int, height: Int)? = (8..<28).contains(k) ? (x: 2 * (k - 8), y: 30, width: 12, height: 36) : nil
                let grid = SkateSample.grid(width: 45, height: 80, x: 0.7 * Double(k), y: 0.3 * Double(k), person: person).map { 128 + ($0 - 128) * contrast }
                meter.add(grid: grid, width: 45, height: 80, sharp: 700, at: Double(k) / SkateEyes.fps)
            }
            for (k, look) in meter.looks.enumerated() { print(String(format: "LAB LOOK %d %d %.4f %.4f %.1f", n, k, look.area, look.speed, look.sharp)) }
        }
        for beat in [0.42, 0.5, 0.63] {
            let song = SkateSample.levels(SkateSample.song(seconds: 20, beat: beat))
            for first in stride(from: 0, through: 1_400, by: 300) { print(String(format: "LAB BEAT %.2f %d %.3f %.2f %.2f %.2f", beat, first, SkateSound.beat(in: song.low[first..<(first + 600)]), song.low[first + 50], song.full[first + 50], song.sharp[first + 50])) }
        }
        let levels = SkateSample.levels(SkateSample.sound(seconds: 24, tricks: [
            .init(pop: 4, landing: 4.45), .init(pop: 11, landing: 11.6, isMade: false), .init(pop: 19, landing: 19.5)
        ], seed: 5))
        for hit in SkateSound.hits(in: levels) { print(String(format: "LAB HIT %.3f %.2f %.2f", hit.time, hit.level, hit.strength)) }
        for item in SkateSound.tries(in: levels) { print(String(format: "LAB SOUND %.3f %.3f %.3f %.3f", item.pop, item.landing, item.score, item.made)) }
    }
}
