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
        func even(_ first: Double, _ last: Double, _ size: Double) -> [(center: Double, width: Double, size: Double)] {
            stride(from: first, through: last + 0.01, by: 0.5).map { (center: $0, width: 0.45, size: size) }
        }
        let shortSeconds = [4.0, 3.5, 4.5, 6, 8, 26]
        let shortRuns: [[(center: Double, width: Double, size: Double)]] = [even(0.8, 3.3, 0.13), even(0.8, 2.8, 0.13), even(0.9, 3.9, 0.12), [(2, 0.5, 0.25), (3.1, 0.7, 0.13), (4.2, 0.6, 0.1)], [(4, 0.8, 0.12)], [(9, 0.8, 0.1)]]
        var short: [[SkateEyes.Look]] = []
        for k in 0..<6 { short.append(SkateSample.looks(seconds: shortSeconds[k], near: shortRuns[k], base: k > 3 ? 0.16 : 0.012, seed: UInt64(20 + k))) }
        let base = SkateEyes.reference(of: short)
        print(String(format: "LAB SREF %.2f %.5f %.5f", base.sharp, base.level, base.quiet))
        var shortSources: [SkatePlan.Source] = []
        for k in 0..<6 {
            for pass in SkateEyes.passes(in: short[k], reference: base) {
                print(String(format: "LAB SPASS %d %.3f %.3f %.3f %.3f %.3f", k, pass.start, pass.end, pass.coreStart, pass.coreEnd, pass.score))
            }
            let found = SkateFinder.find(looks: short[k], reference: base, sounds: k == 1 ? [.init(pop: 1.6, landing: 2.1, score: 0.6, made: 0.9)] : [])
            for item in found.tries { print(String(format: "LAB STRY %d %.3f %.3f %.3f %.2f %.3f %.3f", k, item.pop, item.landing, item.score, item.made, item.movesFrom ?? -1, item.movesTo ?? -1)) }
            for scene in found.scenes { print(String(format: "LAB SSCENE %d %.3f %.3f %.3f", k, scene.start, scene.end, scene.score)) }
            shortSources.append(SkatePlan.Source(clip: k, start: 0, end: shortSeconds[k], speed: 1, tries: found.tries, scenes: found.scenes, frameRate: 60))
        }
        for (n, wish) in [(8.0, true, 0.75, 0.469), (10, true, 0.75, 0.5), (12, true, 0.75, 0.4), (15, true, 0.75, 0.6), (15, true, 1, 0.469), (20, false, 0.75, 0.5), (30, false, 1, 0.44), (30, true, 0.75, 0.469)].enumerated() {
            let shots = SkatePlan.shots(from: shortSources, wish: .init(length: wish.0, isExact: wish.1, tempo: wish.2, period: wish.3, origin: 0.05))
            for shot in shots { print(String(format: "LAB SSHOT %d %d %.3f %.3f %.2f ", n, shot.clip, shot.start, shot.end, shot.slow) + shot.role.rawValue) }
        }
        let near: [[SkateEyes.Look]] = [
            SkateSample.looks(seconds: 40, near: [(8, 0.8, 0.2), (11, 0.5, 0.2), (28, 0.9, 0.2)]),
            SkateSample.looks(seconds: 40, near: [(8, 0.8, 0.2), (10, 0.5, 0.2), (28, 0.9, 0.2)], pans: [9.2...9.4]),
            SkateSample.looks(seconds: 8, near: [(4, 0.8, 0.12)], base: 0.16, seed: 24)
        ]
        let nearBase = SkateEyes.reference(of: near)
        let single: [SkateSound.Try] = [
            .init(pop: 7.8, landing: 8.3, score: 0.6, made: 0.9), .init(pop: 6.1, landing: 6.55, score: 0.32, made: 0.8), .init(pop: 7.6, landing: 8.1, score: 0.33, made: 0.8),
            .init(pop: 20, landing: 20.5, score: 0.35, made: 0.8), .init(pop: 20, landing: 20.5, score: 0.5, made: 0.8), .init(pop: 6.9, landing: 7.4, score: 0.32, made: 0.5)
        ]
        for k in 0..<3 {
            for (n, sound) in single.enumerated() where sound.landing <= Double(near[k].count) / SkateEyes.fps {
                let found = SkateFinder.find(looks: near[k], reference: nearBase, sounds: [sound])
                for item in found.tries { print(String(format: "LAB NTRY %d %d %.3f %.3f %.3f %.2f %d", k, n, item.pop, item.landing, item.score, item.made, item.isRough ? 1 : 0)) }
                for scene in found.scenes { print(String(format: "LAB NSCENE %d %d %.3f %.3f %.3f", k, n, scene.start, scene.end, scene.score)) }
            }
        }
        for (n, contrast) in [Float(1.35), 0.45, 0.2].enumerated() {
            let meter = SkateEyes.Meter(seconds: 3)
            for k in 0..<36 {
                let person: (x: Int, y: Int, width: Int, height: Int)? = (8..<28).contains(k) ? (x: 2 * (k - 8), y: 30, width: 12, height: 36) : nil
                let grid = SkateSample.grid(width: 45, height: 80, x: 0.7 * Double(k), y: 0.3 * Double(k), person: person).map { 128 + ($0 - 128) * contrast }
                meter.add(grid: grid, width: 45, height: 80, sharp: 700, at: Double(k) / SkateEyes.fps)
            }
            for (k, look) in meter.looks.enumerated() { print(String(format: "LAB LOOK %d %d %.4f %.4f %.1f %.4f", n, k, look.area, look.speed, look.sharp, look.sway)) }
        }
        // カメラだけが動いた所
        var swung = SkateSample.looks(seconds: 40, near: [(8, 1.0, 0.2), (13, 0.9, 0.2), (28, 1.0, 0.2)])
        for i in 126..<192 { swung[i].sway = 0.8 * swung[i].area }
        let swungBase = SkateEyes.reference(of: [swung])
        for pass in SkateEyes.passes(in: swung, reference: swungBase) { print(String(format: "LAB CPASS %.3f %.3f %.3f %d", pass.start, pass.end, pass.score, pass.isCamera ? 1 : 0)) }
        let swungRun = SkateSound.Try(pop: 7.8, landing: 8.3, score: 0.6, made: 0.9)
        let swungVoice = SkateSound.Try(pop: 12.4, landing: 13.2, score: 0.56, made: 0.9)
        for (n, sounds) in [[], [swungVoice], [swungRun, swungVoice], [swungRun]].enumerated() {
            let found = SkateFinder.find(looks: swung, reference: swungBase, sounds: sounds)
            for item in found.tries { print(String(format: "LAB CTRY %d %.3f %.3f %.3f %.2f %d", n, item.pop, item.landing, item.score, item.made, item.isRough ? 1 : 0)) }
            for scene in found.scenes { print(String(format: "LAB CSCENE %d %.3f %.3f %.3f", n, scene.start, scene.end, scene.score)) }
        }
        // 追いかけて撮った動画の中で、カメラだけが動いた所
        for (n, base) in [0.12, 0.02].enumerated() {
            var shaken = SkateSample.looks(seconds: 24, near: [(10, 0.8, 0.35)], base: base)
            for i in shaken.indices { shaken[i].sway = (0.9 - 0.01 * Double(i % 7)) * shaken[i].area }
            let own = SkateEyes.reference(of: [shaken])
            for pass in SkateEyes.passes(in: shaken, reference: own) { print(String(format: "LAB CPASS %.3f %.3f %.3f %d", pass.start, pass.end, pass.score, pass.isCamera ? 1 : 0)) }
            for (k, sounds) in [[], [SkateSound.Try(pop: 9.8, landing: 10.3, score: 0.6, made: 0.9), .init(pop: 15.8, landing: 16.3, score: 0.5, made: 0.9)]].enumerated() {
                let found = SkateFinder.find(looks: shaken, reference: own, sounds: sounds)
                for item in found.tries { print(String(format: "LAB CTRY %d %.3f %.3f %.3f %.2f %d", 10 + 10 * n + k, item.pop, item.landing, item.score, item.made, item.isRough ? 1 : 0)) }
                for scene in found.scenes { print(String(format: "LAB CSCENE %d %.3f %.3f %.3f", 10 + 10 * n + k, scene.start, scene.end, scene.score)) }
            }
        }
        // 回ごとに割合がちがうとき
        for (n, shares) in [[0.62, 0.85, 0.68, 0.6], [0.3, 0.72, 0.5, 0.86], [0.7, 0.78, 0.75, 0.82]].enumerated() {
            var mixed = SkateSample.looks(seconds: 40, near: [(6, 1.0, 0.2), (12, 0.8, 0.12), (22, 1.0, 0.18), (33, 1.0, 0.2)])
            for (center, share) in zip([6.0, 12, 22, 33], shares) { for k in Int((center - 2.5) * 12)..<Int((center + 2.5) * 12) { mixed[k].sway = share * mixed[k].area } }
            let own = SkateEyes.reference(of: [mixed])
            for pass in SkateEyes.passes(in: mixed, reference: own) { print(String(format: "LAB CPASS %.3f %.3f %.3f %d", pass.start, pass.end, pass.score, pass.isCamera ? 1 : 0)) }
            let found = SkateFinder.find(looks: mixed, reference: own, sounds: [.init(pop: 11.8, landing: 12.3, score: 0.5, made: 0.9), .init(pop: 21.8, landing: 22.3, score: 0.5, made: 0.9)])
            for item in found.tries { print(String(format: "LAB CTRY %d %.3f %.3f %.3f %.2f %d", 30 + n, item.pop, item.landing, item.score, item.made, item.isRough ? 1 : 0)) }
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
