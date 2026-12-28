import AVFoundation
import CoreGraphics
import CoreImage
import UIKit
import VideoToolbox

// =====================================================================
// 計算で描いた「スケボー」「スノボ」の動画(おまかせ編集の「スケボー」「スノボ」を、書き出しまで通して確かめるため)。
//   人は影絵。左から滑ってきて、弾いて、着地して、右へ抜ける。転ぶ回もある。合間は、待っているだけの時間。
//   カメラは手持ちで少し揺れ、滑る人を少し追い、転んだあとは大きく振る。スケボーの音は車輪・弾く音・着地、雪の上は風だけ
// =====================================================================

struct BoardSample {
    /// 画面を通る 1 回分(秒)
    struct Run {
        var start: Double
        var pop: Double
        var landing: Double
        var end: Double
        var isMade = true
        /// 人の高さ(画面の高さに対する割合)
        var size = 0.42
    }

    var name: String
    var width: Int
    var height: Int
    var seconds: Double
    var fps: Int32
    var runs: [Run]
    var isSnow = false
    /// 誰かが話している所
    var voices: [ClosedRange<Double>] = []
    /// 会場に大きな音楽が流れているか
    var hasLoudMusic = false
    /// 滑る人を、カメラでどれだけ追うか(画面の幅に対する割合)
    var follow = 0.2
    var seed: UInt64

    /// 縦・60 コマ。4 回滑って、2 回目に転ぶ。4 回目がいちばん高い
    static let park = BoardSample(name: "park", width: 540, height: 960, seconds: 38, fps: 60, runs: [
        Run(start: 3, pop: 5, landing: 5.45, end: 7.4, size: 0.40),
        Run(start: 11, pop: 13.2, landing: 13.7, end: 17, isMade: false, size: 0.44),
        Run(start: 20, pop: 22.1, landing: 22.5, end: 24.6, size: 0.36),
        Run(start: 28, pop: 30.2, landing: 30.85, end: 33, size: 0.50)
    ], voices: [8.2...10.2, 34.2...35.6], seed: 21)

    /// 横・30 コマ。3 回滑って、1 回目に転ぶ。カメラが滑る人を追う
    static let street = BoardSample(name: "street", width: 960, height: 540, seconds: 30, fps: 30, runs: [
        Run(start: 2.5, pop: 4.5, landing: 4.9, end: 7.6, isMade: false, size: 0.55),
        Run(start: 11, pop: 13, landing: 13.5, end: 15.5, size: 0.52),
        Run(start: 19, pop: 21, landing: 21.4, end: 23.4, size: 0.40)
    ], voices: [16.4...18.2], follow: 0.9, seed: 22)

    /// 雪の上(縦・60 コマ)。2 回目に転ぶ。3 回目のジャンプがいちばん長い
    static let slope = BoardSample(name: "slope", width: 540, height: 960, seconds: 36, fps: 60, runs: [
        Run(start: 3, pop: 5.2, landing: 6, end: 8.2, size: 0.36),
        Run(start: 12.5, pop: 14.7, landing: 15.4, end: 18.2, isMade: false, size: 0.40),
        Run(start: 22, pop: 24.2, landing: 25.3, end: 27.5, size: 0.44)
    ], isSnow: true, voices: [30...32.5], seed: 23)

    /// 雪の上(縦・30 コマ)
    static let kicker = BoardSample(name: "kicker", width: 540, height: 960, seconds: 22, fps: 30, runs: [
        Run(start: 2, pop: 4.1, landing: 4.8, end: 6.9, size: 0.38),
        Run(start: 11, pop: 13.2, landing: 14.1, end: 16.3, size: 0.42)
    ], isSnow: true, seed: 24)

    /// 1 回滑るごとに撮った、短い動画(いちばん多い撮り方)。2 本目と 5 本目は転ぶ。6 本目がいちばん高い。最後の 1 本には、だれもいない
    static let tries: [BoardSample] = [
        short("try1", 5.5, Run(start: 0.3, pop: 2.3, landing: 2.7, end: 4.9, size: 0.42), seed: 31),
        short("try2", 5, Run(start: 0.4, pop: 2.4, landing: 2.85, end: 4.6, isMade: false, size: 0.44), seed: 32),
        short("try3", 6.5, Run(start: 1.2, pop: 3.2, landing: 3.6, end: 5.6, size: 0.38), seed: 33),
        short("try4", 4.2, Run(start: -0.6, pop: 1.4, landing: 1.8, end: 3.9, size: 0.46), seed: 34),
        short("try5", 7.5, Run(start: 2, pop: 4.1, landing: 4.5, end: 6.6, isMade: false, size: 0.40), seed: 35),
        short("try6", 5.2, Run(start: 0.6, pop: 2.7, landing: 3.35, end: 5, size: 0.50), seed: 36),
        short("wait", 4, nil, seed: 37)
    ]

    /// 雪の上で、1 回滑るごとに撮った、短い動画。2 本目は転ぶ。3 本目のジャンプがいちばん長い
    static let laps: [BoardSample] = [
        short("run1", 6, Run(start: 0.5, pop: 2.7, landing: 3.4, end: 5.6, size: 0.38), isSnow: true, seed: 41),
        short("run2", 7, Run(start: 1.2, pop: 3.4, landing: 4.1, end: 6.4, isMade: false, size: 0.42), isSnow: true, seed: 42),
        short("run3", 5.5, Run(start: 0.2, pop: 2.4, landing: 3.4, end: 5.4, size: 0.44), isSnow: true, seed: 43),
        short("run4", 8, Run(start: 1.5, pop: 3.7, landing: 4.5, end: 6.8, size: 0.36), isSnow: true, seed: 44)
    ]

    private static func short(_ name: String, _ seconds: Double, _ run: Run?, isSnow: Bool = false, seed: UInt64) -> BoardSample {
        BoardSample(name: name, width: 540, height: 960, seconds: seconds, fps: 30, runs: run.map { [$0] } ?? [], isSnow: isSnow, seed: seed)
    }

    /// SyntheticFootage.writeClip に渡す形
    var spec: SyntheticClipSpec {
        let world = self.world()
        let samples = self.sound()
        var spec = SyntheticClipSpec(name: name, width: width, height: height, duration: seconds, fps: fps,
                                     visuals: [(.moving, 1)], sounds: [(.silence, 1)], seed: seed)
        spec.painter = { ctx, time in self.paint(ctx, world, at: time) }
        spec.sound = { time in
            let i = Int(time * Self.rate)
            return samples.indices.contains(i) ? samples[i] : 0
        }
        return spec
    }

    // MARK: - 動き

    private static func smooth(_ from: Double, _ to: Double, _ time: Double) -> Double {
        let x = min(1, max(0, (time - from) / max(0.001, to - from)))
        return x * x * (3 - 2 * x)
    }

    /// 画面の左端の外(0)から右端の外(1)まで、どこにいるか
    private func progress(_ run: Run, at time: Double) -> Double {
        if run.isMade { return min(1, max(0, (time - run.start) / (run.end - run.start))) }
        let pace = 0.5 / ((run.pop + run.landing) / 2 - run.start)
        if time <= run.landing { return max(0, (time - run.start) * pace) }
        return (run.landing - run.start) * pace + 0.05 * (1 - exp(-(time - run.landing) / 0.25))
    }

    /// カメラの位置(画面の幅・高さに対する割合)
    private func camera(at time: Double) -> (x: Double, y: Double) {
        var x = 0.008 * sin(0.9 * time) + 0.004 * sin(2.3 * time + 1)
        let y = 0.005 * sin(1.1 * time + 0.5)
        for run in runs {
            if run.isMade || follow > 0.3 {
                let follows = Self.smooth(run.start - 1, run.start, time) * (1 - Self.smooth(run.end, run.end + 1, time))
                x += follow * (progress(run, at: time) - 0.5) * follows
            }
            // 転んだあと、カメラを大きく振って戻る
            if !run.isMade { x += 0.9 * Self.smooth(run.end - 0.1, run.end + 0.4, time) }
        }
        return (x, y)
    }

    // MARK: - 絵

    private func roll(_ n: Int) -> Double { SyntheticTimeline.hash01(seed &+ 500, UInt64(n)) }

    /// 動かない背景(カメラの動く分だけ広く描いておく)。半分の細かさで描いて広げ、本物の映像のように少しやわらかくする
    private func world() -> CGImage? {
        let falls = Double(runs.filter { !$0.isMade }.count)
        let size = CGSize(width: Double(width) * (1.3 + follow + 0.9 * falls), height: Double(height) * 1.1)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 0.5
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            if isSnow {
                drawSlope(context.cgContext, size)
            } else {
                drawStreet(context.cgContext, size)
            }
        }
        return image.cgImage
    }

    private func fill(_ ctx: CGContext, _ red: Double, _ green: Double, _ blue: Double, _ rect: CGRect) {
        ctx.setFillColor(CGColor(red: red, green: green, blue: blue, alpha: 1))
        ctx.fill(rect)
    }

    /// 夕方の街(左上が原点)
    private func drawStreet(_ ctx: CGContext, _ size: CGSize) {
        let wide = Double(size.width)
        let high = Double(size.height)
        let ground = high * 0.68
        fill(ctx, 0.56, 0.60, 0.72, CGRect(x: 0, y: 0, width: wide, height: high))
        var x = 0.0
        var n = 0
        while x < wide {
            let across = 70 + 90 * roll(n)
            let tall = ground * (0.35 + 0.5 * roll(n + 1))
            let tone = 0.28 + 0.4 * roll(n + 2)
            fill(ctx, tone, tone * 0.95, tone * 0.92, CGRect(x: x, y: ground - tall, width: across, height: tall))
            var row = ground - tall + 14
            var k = 0
            while row < ground - 34 {
                var column = x + 8
                while column < x + across - 18 {
                    let isLit = roll(n * 40 + k + 1000) > 0.82
                    fill(ctx, isLit ? 0.80 : tone * 0.72, isLit ? 0.70 : tone * 0.74, isLit ? 0.46 : tone * 0.80,
                         CGRect(x: column, y: row, width: 14, height: 18))
                    column += 28
                    k += 1
                }
                row += 34
            }
            x += across
            n += 3
        }
        fill(ctx, 0.52, 0.51, 0.50, CGRect(x: 0, y: ground, width: wide, height: high - ground))
        for i in 0..<Int(wide / 5) {
            let tone = 0.40 + 0.25 * roll(i * 5 + 9000)
            fill(ctx, tone, tone, tone * 0.98, CGRect(x: wide * roll(i * 5 + 9001), y: ground + (high - ground) * roll(i * 5 + 9002),
                                                      width: 14 + 40 * roll(i * 5 + 9003), height: 6 + 16 * roll(i * 5 + 9004)))
        }
        fill(ctx, 0.80, 0.78, 0.74, CGRect(x: 0, y: ground, width: wide, height: 7))
    }

    /// 晴れた日の雪の斜面(左上が原点)
    private func drawSlope(_ ctx: CGContext, _ size: CGSize) {
        let wide = Double(size.width)
        let high = Double(size.height)
        fill(ctx, 0.36, 0.60, 0.90, CGRect(x: 0, y: 0, width: wide, height: high))
        func hill(_ left: Double, _ right: Double, _ color: CGColor) {
            ctx.setFillColor(color)
            ctx.beginPath()
            ctx.addLines(between: [CGPoint(x: 0, y: high * left), CGPoint(x: wide, y: high * right), CGPoint(x: wide, y: high), CGPoint(x: 0, y: high)])
            ctx.fillPath()
        }
        hill(0.30, 0.42, CGColor(red: 0.74, green: 0.83, blue: 0.93, alpha: 1))
        // 木
        for i in 0..<Int(wide / 26) {
            let x = wide * roll(i * 3 + 4000)
            let foot = high * (0.40 + 0.06 * roll(i * 3 + 4001))
            let tall = high * (0.05 + 0.06 * roll(i * 3 + 4002))
            ctx.setFillColor(CGColor(red: 0.12, green: 0.26, blue: 0.20, alpha: 1))
            ctx.beginPath()
            ctx.addLines(between: [CGPoint(x: x, y: foot - tall), CGPoint(x: x + tall * 0.32, y: foot), CGPoint(x: x - tall * 0.32, y: foot)])
            ctx.fillPath()
        }
        hill(0.44, 0.60, CGColor(red: 0.95, green: 0.97, blue: 1, alpha: 1))
        // 雪の凹凸の影と、滑った跡
        for i in 0..<Int(wide / 4) {
            let tone = 0.78 + 0.16 * roll(i * 5 + 6000)
            fill(ctx, tone * 0.95, tone * 0.98, min(1, tone * 1.06), CGRect(x: wide * roll(i * 5 + 6001), y: high * (0.62 + 0.38 * roll(i * 5 + 6002)),
                                                                           width: 18 + 60 * roll(i * 5 + 6003), height: 4 + 12 * roll(i * 5 + 6004)))
        }
    }

    /// 1 コマ(左下が原点)
    private func paint(_ ctx: CGContext, _ world: CGImage?, at time: Double) {
        let wide = Double(width)
        let high = Double(height)
        let camera = self.camera(at: time)
        if let world {
            let left = -(0.15 + follow / 2 + camera.x) * wide
            let bottom = -(0.05 + camera.y) * high
            ctx.interpolationQuality = .low
            ctx.draw(world, in: CGRect(x: left, y: bottom, width: Double(world.width) * 2, height: Double(world.height) * 2))
        }
        for run in runs where time >= run.start && time <= run.end + 0.6 {
            let place = progress(run, at: time)
            var x = (-0.15 + 1.3 * place) * wide
            // 転んだあとは、その場に残る(カメラが振れると、画面の外へ出る)
            if !run.isMade, time > run.landing { x -= (camera.x - self.camera(at: run.landing + 0.5).x) * wide }
            // 雪の上では、右下へ下りながら近づく
            let ground = isSnow ? 0.40 - 0.24 * place : 0.17
            let tall = run.size * high * (isSnow ? 0.75 + 0.35 * place : 1)
            drawRider(ctx, run, at: time, x: x, y: (ground - camera.y) * high, tall: tall)
        }
    }

    /// 板に乗った人。x・y は板の真ん中、tall は人の高さ(画素)
    private func drawRider(_ ctx: CGContext, _ run: Run, at time: Double, x: Double, y: Double, tall: Double) {
        let air = min(1, max(0, (time - run.pop) / (run.landing - run.pop)))
        let jump = 4 * air * (1 - air)
        let fallen = run.isMade ? 0 : Self.smooth(run.landing, run.landing + 0.35, time)
        // 弾く前と着地のあとに、しゃがむ
        let load = exp(-pow((time - run.pop + 0.12) / 0.16, 2))
        let absorb = exp(-pow((time - run.landing - 0.10) / 0.18, 2))
        let crouch = min(1, 0.25 + 0.6 * load + 0.7 * absorb + 0.5 * jump)
        let height = jump * (isSnow ? 0.75 : 0.42)

        // 板
        ctx.saveGState()
        let slide = fallen > 0 ? (time - run.landing) * 0.9 : 0
        ctx.translateBy(x: x + slide * tall, y: y + height * tall)
        ctx.scaleBy(x: tall, y: tall)
        let length = isSnow ? 0.62 : 0.44
        // 空中で板を 1 回転させる(スケボーだけ)
        let face = isSnow ? 1 : abs(cos(2 * Double.pi * air))
        let thick = 0.018 + 0.05 * (1 - face)
        ctx.setFillColor(isSnow ? CGColor(red: 0.85, green: 0.15, blue: 0.35, alpha: 1) : CGColor(red: 0.93, green: 0.74, blue: 0.42, alpha: 1))
        ctx.fill(CGRect(x: -length / 2, y: -thick / 2, width: length, height: thick))
        if !isSnow {
            ctx.setFillColor(CGColor(red: 0.95, green: 0.95, blue: 0.93, alpha: 1))
            for wheel in [-0.15, 0.15] { ctx.fillEllipse(in: CGRect(x: wheel - 0.022, y: -0.052, width: 0.044, height: 0.044)) }
        }
        ctx.restoreGState()

        // 人。転ぶときは、後ろへ倒れて、横になる
        ctx.saveGState()
        ctx.translateBy(x: x - 0.10 * fallen * tall, y: y + (height + 0.03) * tall)
        ctx.scaleBy(x: tall, y: tall)
        ctx.rotate(by: 1.45 * fallen)
        let pants = isSnow ? CGColor(red: 0.16, green: 0.20, blue: 0.36, alpha: 1) : CGColor(red: 0.13, green: 0.15, blue: 0.22, alpha: 1)
        let jacket = isSnow ? CGColor(red: 0.98, green: 0.72, blue: 0.10, alpha: 1) : CGColor(red: 0.86, green: 0.22, blue: 0.18, alpha: 1)
        let skin = CGColor(red: 0.93, green: 0.75, blue: 0.60, alpha: 1)
        func limb(_ points: [CGPoint], _ width: Double, _ color: CGColor) {
            ctx.setStrokeColor(color)
            ctx.setLineWidth(width)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.beginPath()
            ctx.addLines(between: points)
            ctx.strokePath()
        }
        let hip = CGPoint(x: -0.02 - 0.05 * crouch, y: 0.50 - 0.20 * crouch)
        let neck = CGPoint(x: hip.x + 0.04 + 0.12 * crouch, y: hip.y + 0.31 - 0.06 * crouch)
        let bend = 0.04 + 0.11 * crouch
        let feet = [CGPoint(x: -0.14, y: 0.02), CGPoint(x: 0.14, y: 0.02)]
        limb([hip, CGPoint(x: (hip.x + feet[0].x) / 2 - bend * 0.5, y: hip.y * 0.52), feet[0]], 0.095, pants)
        limb([hip, CGPoint(x: (hip.x + feet[1].x) / 2 + bend, y: hip.y * 0.55), feet[1]], 0.095, pants)
        limb([hip, neck], 0.15, jacket)
        let reach = 0.10 + 0.16 * jump
        limb([neck, CGPoint(x: neck.x - 0.15, y: neck.y - 0.08 + reach * 0.5), CGPoint(x: neck.x - 0.27, y: neck.y - 0.12 + reach)], 0.055, jacket)
        limb([neck, CGPoint(x: neck.x + 0.14, y: neck.y - 0.10 + reach * 0.4), CGPoint(x: neck.x + 0.25, y: neck.y - 0.16 + reach)], 0.055, jacket)
        ctx.setFillColor(skin)
        ctx.fillEllipse(in: CGRect(x: neck.x - 0.035, y: neck.y + 0.045, width: 0.12, height: 0.13))
        ctx.setFillColor(CGColor(red: 0.10, green: 0.10, blue: 0.12, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: neck.x - 0.045, y: neck.y + 0.105, width: 0.135, height: 0.085))
        ctx.restoreGState()
    }

    // MARK: - 音

    private static let rate = 44_100.0

    private func sound() -> [Float] {
        let count = Int(seconds * Self.rate)
        var dice = SkateSample.Dice(seed: seed)
        var out = [Float](repeating: 0, count: count)
        /// 人の近さ(画面の真ん中を通るときに大きい)
        func near(_ run: Run, _ time: Double) -> Double {
            exp(-pow((progress(run, at: time) - 0.5) / 0.32, 2)) * run.size / 0.45
        }
        // 滑る音と風の大きさは、64 個ごとに決める
        var rolling = 0.0
        var wind = 0.0
        var low = 0.0
        for i in 0..<count {
            let time = Double(i) / Self.rate
            if i % 64 == 0 {
                rolling = 0
                for run in runs where time > run.start && time < (run.isMade ? run.end : run.landing) && !(time > run.pop && time < run.landing) {
                    rolling = max(rolling, 0.09 * near(run, time))
                }
                wind = isSnow ? 0.055 + 0.03 * sin(0.6 * time) + 0.02 * sin(1.7 * time + 2) : 0.004
            }
            let noise = dice.next() * 2 - 1
            low += 0.03 * (noise - low)
            var value = isSnow ? rolling * 0.5 * noise : rolling * (0.6 * noise + 5 * low)
            value += wind * (isSnow ? 7 : 5) * low + 0.0015 * noise
            if hasLoudMusic { value += 0.7 * Double(SyntheticSoundSynth.musicSample(t: time)) }
            if voices.contains(where: { $0.contains(time) }) {
                value += 0.5 * Double(SyntheticSoundSynth.clipSample(sounds: [(.speechLike, 10_000)], seed: seed, t: time))
            }
            out[i] = Float(value)
        }
        guard !isSnow else { return out }
        func hit(_ time: Double, _ strength: Double, thump: Double) {
            let first = Int(time * Self.rate)
            for k in 0..<Int(0.09 * Self.rate) where first + k < count {
                let age = Double(k) / Self.rate
                let knock = (dice.next() * 2 - 1) * exp(-age / 0.007)
                let body = thump * sin(2 * Double.pi * 95 * age) * exp(-age / 0.03)
                out[first + k] += Float(strength * (knock + body))
            }
        }
        for run in runs {
            let close = run.size / 0.45
            hit(run.pop, 0.42 * close, thump: 0.2)
            hit(run.landing, 0.62 * close, thump: 0.7)
            guard !run.isMade else { continue }
            // 板がはねて、転がっていく
            for (delay, strength) in [(0.19, 0.40), (0.41, 0.28), (0.72, 0.18), (1.10, 0.10)] { hit(run.landing + delay, strength * close, thump: 0.1) }
        }
        return out.map { max(-0.98, min(0.98, $0)) }
    }
}

// MARK: - iPhone で撮ったのと同じ形のファイル

/// iPhone の標準の設定で撮った動画と同じ形に書き直す: HEVC 10 ビット・HDR(HLG)・ステレオの音。
/// 縦の動画は、横向きのまま記録して「右へ 90 度回す」の印を付ける。明るい所は、ふつうの白よりも明るくする(HDR の空や雪)
enum PhoneFootage {
    static func write(_ source: URL, to url: URL) async throws {
        try? FileManager.default.removeItem(at: url)
        let asset = AVURLAsset(url: source)
        let pictures = try await asset.loadTracks(withMediaType: .video)
        let sounds = try await asset.loadTracks(withMediaType: .audio)
        guard let picture = pictures.first, let sound = sounds.first else {
            throw SyntheticFootageError.writerFailed(url.lastPathComponent, "tracks")
        }
        let upright = try await picture.load(.naturalSize)
        let isTall = upright.height > upright.width
        // 2 倍の大きさ(1080p)で記録する
        let long = Int(max(upright.width, upright.height)) * 2
        let short = Int(min(upright.width, upright.height)) * 2

        let reader = try AVAssetReader(asset: asset)
        let frames = AVAssetReaderTrackOutput(track: picture, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        let samples = AVAssetReaderAudioMixOutput(audioTracks: [sound], audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
        ])
        reader.add(frames)
        reader.add(samples)

        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let colors: [String: Any] = [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020
        ]
        let compression: [String: Any] = [
            AVVideoAverageBitRateKey: 8_000_000,
            AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel as String
        ]
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc.rawValue, AVVideoWidthKey: long, AVVideoHeightKey: short,
            AVVideoColorPropertiesKey: colors, AVVideoCompressionPropertiesKey: compression
        ])
        videoInput.expectsMediaDataInRealTime = false
        if isTall { videoInput.transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: CGFloat(short), ty: 0) }
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: videoInput, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
            kCVPixelBufferWidthKey as String: long,
            kCVPixelBufferHeightKey as String: short
        ])
        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 160_000
        ])
        audioInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoInput), writer.canAdd(audioInput) else { throw SyntheticFootageError.cannotAddInput(url.lastPathComponent) }
        writer.add(videoInput)
        writer.add(audioInput)
        guard reader.startReading(), writer.startWriting() else {
            throw SyntheticFootageError.writerFailed(url.lastPathComponent, (reader.error ?? writer.error)?.localizedDescription ?? "start")
        }
        writer.startSession(atSourceTime: .zero)
        // 正しい向きの絵(左下が原点)を 2 倍にして、横向きに寝かせる
        let turn = isTall ? CGAffineTransform(a: 0, b: 2, c: -2, d: 0, tx: CGFloat(long), ty: 0) : CGAffineTransform(scaleX: 2, y: 2)
        await SyntheticFootage.pump([
            .init(input: videoInput, producer: Pictures(output: frames, adaptor: adaptor, turn: turn)),
            .init(input: audioInput, producer: Sounds(output: samples, input: audioInput))
        ])
        try await SyntheticFootage.finish(writer, name: url.lastPathComponent)
    }

    private final class Pictures: SampleProducer, @unchecked Sendable {
        private let output: AVAssetReaderTrackOutput
        private let adaptor: AVAssetWriterInputPixelBufferAdaptor
        private let turn: CGAffineTransform
        private let space = CGColorSpace(name: CGColorSpace.itur_2100_HLG)
        private let context: CIContext = {
            guard let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB) else { return CIContext() }
            return CIContext(options: [.workingColorSpace: linear, .workingFormat: CIFormat.RGBAh])
        }()

        init(output: AVAssetReaderTrackOutput, adaptor: AVAssetWriterInputPixelBufferAdaptor, turn: CGAffineTransform) {
            self.output = output
            self.adaptor = adaptor
            self.turn = turn
        }

        func appendNext() -> Bool {
            autoreleasepool {
                guard let sample = output.copyNextSampleBuffer(), let source = CMSampleBufferGetImageBuffer(sample),
                      let pool = adaptor.pixelBufferPool else { return false }
                var made: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &made)
                guard let target = made else { return false }
                CVBufferSetAttachment(target, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
                CVBufferSetAttachment(target, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_2100_HLG, .shouldPropagate)
                CVBufferSetAttachment(target, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)
                // x + x²: 暗い所はそのまま、白は 2 倍の明るさ
                let curve = CIVector(x: 0, y: 1, z: 1, w: 0)
                let image = CIImage(cvPixelBuffer: source)
                    .applyingFilter("CIColorPolynomial", parameters: ["inputRedCoefficients": curve, "inputGreenCoefficients": curve, "inputBlueCoefficients": curve])
                    .transformed(by: turn)
                context.render(image, to: target, bounds: CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(target), height: CVPixelBufferGetHeight(target)), colorSpace: space)
                return adaptor.append(target, withPresentationTime: CMSampleBufferGetPresentationTimeStamp(sample))
            }
        }
    }

    private final class Sounds: SampleProducer, @unchecked Sendable {
        private let output: AVAssetReaderAudioMixOutput
        private let input: AVAssetWriterInput

        init(output: AVAssetReaderAudioMixOutput, input: AVAssetWriterInput) {
            self.output = output
            self.input = input
        }

        func appendNext() -> Bool { output.copyNextSampleBuffer().map { input.append($0) } ?? false }
    }
}
