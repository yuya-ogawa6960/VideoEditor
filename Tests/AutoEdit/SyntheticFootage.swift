import Foundation
import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import UIKit

// =====================================================================
// おまかせ編集の検査に使う「作り物の動画」(ダウンロードも ffmpeg も使わない)。
// AVAssetWriter で H.264 + AAC の .mov を書く。アプリのコードは呼ばない(AutoEditHarness.swift だけが呼ぶ)。
//
// 映像の場面(SyntheticVisual):
//   moving … 色の付いた丸がゆっくり動く / cuts … 2 秒ごとに背景と四角が変わる(場面の切り替わり)
//   shaky  … moving をコマごとにでたらめにずらす(手ぶれ) / dark … ほぼ真っ黒 / flat … 動きの無い灰色(ぼけた画)
// 音(SyntheticSound):
//   silence … ごく小さな雑音だけ / tones … 0.35 秒の「ピッ」を 0.8 秒ごと / speechLike … 声のような音(倍音 + 音節の抑揚 + 息つぎ)
// 左上に「クリップ名・場面・秒」を焼き込むので、書き出した動画を見ればどこが使われたか分かる。
// =====================================================================

enum SyntheticVisual: String {
    case moving, cuts, shaky, dark, flat
}

enum SyntheticSound: String {
    case silence, tones, speechLike
}

struct SyntheticClipSpec {
    var name: String
    var width: Int
    var height: Int
    var duration: Double
    var fps: Int32 = 15
    /// 場面の並び(最後まで行ったら頭からくり返す)
    var visuals: [(kind: SyntheticVisual, seconds: Double)]
    /// 音の並び(最後まで行ったら頭からくり返す)
    var sounds: [(kind: SyntheticSound, seconds: Double)]
    var seed: UInt64
    /// 絵と音を自分で描くとき(時刻 → コマ・音の値。BoardSample)。原点は左下
    var painter: ((CGContext, Double) -> Void)? = nil
    var sound: ((Double) -> Float)? = nil

    var orientationLabel: String { width >= height ? "\(width)x\(height) landscape" : "\(width)x\(height) portrait" }
}

enum SyntheticFootageError: LocalizedError {
    case cannotAddInput(String)
    case writerFailed(String, String)
    case audioFormat(OSStatus)

    var errorDescription: String? {
        switch self {
        case .cannotAddInput(let name): return "AVAssetWriter refused an input for \(name)"
        case .writerFailed(let name, let detail): return "writing \(name) failed: \(detail)"
        case .audioFormat(let status): return "could not create the PCM format description (\(status))"
        }
    }
}

// MARK: - 時刻 → 場面

enum SyntheticTimeline {
    /// t 秒の場面と、その場面の頭からの秒、場面の通し番号
    static func segment<K>(_ list: [(kind: K, seconds: Double)], at t: Double) -> (kind: K, local: Double, index: Int) {
        let total = list.reduce(0.0) { $0 + $1.seconds }
        guard let first = list.first else { fatalError("empty segment list") }
        guard total > 0 else { return (first.kind, t, 0) }
        let cycle = floor(max(0, t) / total)
        var local = max(0, t) - cycle * total
        for (i, item) in list.enumerated() {
            if local < item.seconds {
                return (item.kind, local, Int(cycle) * list.count + i)
            }
            local -= item.seconds
        }
        let last = list[list.count - 1]
        return (last.kind, last.seconds, Int(cycle) * list.count + list.count - 1)
    }

    /// 0..<1 の決まった乱数(同じ引数なら毎回同じ)
    static func hash01(_ a: UInt64, _ b: UInt64) -> Double {
        var z = a &* 0x9E37_79B9_7F4A_7C15 &+ b &* 0xBF58_476D_1CE4_E5B9 &+ 0x94D0_49BB_1331_11EB
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z = z ^ (z >> 31)
        return Double(z >> 11) / 9_007_199_254_740_992.0
    }
}

// MARK: - 書き出し

enum SyntheticFootage {
    static let audioSampleRate = 44_100

    /// 映像 + 音声の .mov を書く
    static func writeClip(_ spec: SyntheticClipSpec, to url: URL) async throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let compression: [String: Any] = [
            AVVideoAverageBitRateKey: 3_000_000,
            AVVideoExpectedSourceFrameRateKey: Int(spec.fps),
            AVVideoMaxKeyFrameIntervalKey: Int(spec.fps) * 2
        ]
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264.rawValue,
            AVVideoWidthKey: spec.width,
            AVVideoHeightKey: spec.height,
            AVVideoCompressionPropertiesKey: compression
        ]
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: spec.width,
                kCVPixelBufferHeightKey as String: spec.height
            ])
        let audioInput = makeAudioInput()
        guard writer.canAdd(videoInput), writer.canAdd(audioInput) else {
            throw SyntheticFootageError.cannotAddInput(url.lastPathComponent)
        }
        writer.add(videoInput)
        writer.add(audioInput)
        guard writer.startWriting() else {
            throw SyntheticFootageError.writerFailed(url.lastPathComponent, writer.error?.localizedDescription ?? "startWriting")
        }
        writer.startSession(atSourceTime: .zero)

        let sounds = spec.sounds
        let seed = spec.seed
        let video = VideoFrameProducer(spec: spec, adaptor: adaptor)
        let own = spec.sound
        let audio = try AudioChunkProducer(input: audioInput, duration: spec.duration, sampleRate: audioSampleRate) { t in
            own?(t) ?? SyntheticSoundSynth.clipSample(sounds: sounds, seed: seed, t: t)
        }
        await pump([PumpJob(input: videoInput, producer: video), PumpJob(input: audioInput, producer: audio)])
        try await finish(writer, name: url.lastPathComponent)
    }

    /// 音声だけの .m4a(BGM の代わり。120 BPM のキック・ハイハット・和音)
    static func writeMusic(duration: Double, to url: URL) async throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .m4a)
        let audioInput = makeAudioInput()
        guard writer.canAdd(audioInput) else { throw SyntheticFootageError.cannotAddInput(url.lastPathComponent) }
        writer.add(audioInput)
        guard writer.startWriting() else {
            throw SyntheticFootageError.writerFailed(url.lastPathComponent, writer.error?.localizedDescription ?? "startWriting")
        }
        writer.startSession(atSourceTime: .zero)
        let audio = try AudioChunkProducer(input: audioInput, duration: duration, sampleRate: audioSampleRate) { t in
            SyntheticSoundSynth.musicSample(t: t)
        }
        await pump([PumpJob(input: audioInput, producer: audio)])
        try await finish(writer, name: url.lastPathComponent)
    }

    private static func makeAudioInput() -> AVAssetWriterInput {
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: audioSampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64_000
        ])
        input.expectsMediaDataInRealTime = false
        return input
    }

    private static func finish(_ writer: AVAssetWriter, name: String) async throws {
        if writer.status == .writing {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                writer.finishWriting {
                    continuation.resume()
                }
            }
        }
        guard writer.status == .completed else {
            throw SyntheticFootageError.writerFailed(name, writer.error?.localizedDescription ?? "status \(writer.status.rawValue)")
        }
    }

    // MARK: 流し込み

    private struct PumpJob {
        let input: AVAssetWriterInput
        let producer: SampleProducer
    }

    /// 各入力に requestMediaDataWhenReady で流し込み、全部終わるまで待つ(書き手が止まったときのため 10 分で打ち切る)
    private static func pump(_ jobs: [PumpJob]) async {
        let group = DispatchGroup()
        for (i, job) in jobs.enumerated() {
            group.enter()
            let flag = PumpFlag()
            let input = job.input
            let producer = job.producer
            let queue = DispatchQueue(label: "autoedit.synthetic.pump.\(i)")
            input.requestMediaDataWhenReady(on: queue) {
                if flag.done { return }
                while input.isReadyForMoreMediaData {
                    if !producer.appendNext() {
                        flag.done = true
                        input.markAsFinished()
                        group.leave()
                        return
                    }
                }
            }
        }
        let once = OnceFlag()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            group.notify(queue: .global()) {
                if once.claim() { continuation.resume() }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 600) {
                if once.claim() { continuation.resume() }
            }
        }
    }
}

protocol SampleProducer: AnyObject {
    /// 1 つ分を追加する。もう無い・失敗したときは false
    func appendNext() -> Bool
}

private final class PumpFlag: @unchecked Sendable {
    var done = false
}

private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false
    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
}

// MARK: - 映像

private final class VideoFrameProducer: SampleProducer, @unchecked Sendable {
    private let spec: SyntheticClipSpec
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let totalFrames: Int
    private let colorSpace = CGColorSpaceCreateDeviceRGB()
    private var frame = 0

    init(spec: SyntheticClipSpec, adaptor: AVAssetWriterInputPixelBufferAdaptor) {
        self.spec = spec
        self.adaptor = adaptor
        self.totalFrames = max(1, Int((spec.duration * Double(spec.fps)).rounded()))
    }

    func appendNext() -> Bool {
        guard frame < totalFrames else { return false }
        guard let buffer = makeBuffer() else { return false }
        SyntheticPainter.paint(buffer, spec: spec, frame: frame, colorSpace: colorSpace)
        let time = CMTime(value: CMTimeValue(frame), timescale: spec.fps)
        guard adaptor.append(buffer, withPresentationTime: time) else { return false }
        frame += 1
        return true
    }

    private func makeBuffer() -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        if let pool = adaptor.pixelBufferPool {
            CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
        }
        if buffer == nil {
            let attributes: [String: Any] = [
                kCVPixelBufferCGImageCompatibilityKey as String: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
            ]
            CVPixelBufferCreate(kCFAllocatorDefault, spec.width, spec.height, kCVPixelFormatType_32BGRA,
                                attributes as CFDictionary, &buffer)
        }
        return buffer
    }
}

private enum SyntheticPainter {
    static func paint(_ buffer: CVPixelBuffer, spec: SyntheticClipSpec, frame: Int, colorSpace: CGColorSpace) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let ctx = CGContext(data: base, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: colorSpace,
                                  bitmapInfo: bitmapInfo) else { return }
        let w = CGFloat(width)
        let h = CGFloat(height)
        let t = Double(frame) / Double(spec.fps)
        if let painter = spec.painter {
            painter(ctx, t)
            drawLabel(ctx, w: w, h: h, text: "\(spec.name) \(String(format: "%.1f", t))s")
            return
        }
        let segment = SyntheticTimeline.segment(spec.visuals, at: t)

        switch segment.kind {
        case .moving:
            drawMoving(ctx, w: w, h: h, t: t, seed: spec.seed, brightness: 1)
        case .shaky:
            let side = Double(min(w, h))
            let dx = (SyntheticTimeline.hash01(spec.seed &+ 11, UInt64(frame) &* 2) - 0.5) * 0.14 * side
            let dy = (SyntheticTimeline.hash01(spec.seed &+ 11, UInt64(frame) &* 2 &+ 1) - 0.5) * 0.14 * side
            ctx.saveGState()
            ctx.translateBy(x: CGFloat(dx), y: CGFloat(dy))
            drawMoving(ctx, w: w, h: h, t: t, seed: spec.seed, brightness: 1)
            ctx.restoreGState()
        case .cuts:
            drawCuts(ctx, w: w, h: h, local: segment.local, index: segment.index, seed: spec.seed)
        case .dark:
            ctx.setFillColor(red: 0.02, green: 0.02, blue: 0.03, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            let r = min(w, h) * 0.1
            let x = w * CGFloat(0.5 + 0.3 * sin(t * 0.8))
            let y = h * CGFloat(0.5 + 0.2 * cos(t * 0.6))
            ctx.setFillColor(red: 0.08, green: 0.07, blue: 0.06, alpha: 1)
            ctx.fillEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
        case .flat:
            let g = CGFloat(0.5 + 0.02 * sin(t * 0.3))
            ctx.setFillColor(red: g, green: g, blue: g, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        }

        drawLabel(ctx, w: w, h: h, text: "\(spec.name)  \(segment.kind.rawValue)  \(String(format: "%5.1f", t))s")
    }

    private static func color(hue: Double, saturation: CGFloat, brightness: CGFloat) -> CGColor {
        var hueValue = hue.truncatingRemainder(dividingBy: 1)
        if hueValue < 0 { hueValue += 1 }
        return UIColor(hue: CGFloat(hueValue), saturation: saturation, brightness: brightness, alpha: 1).cgColor
    }

    private static func drawMoving(_ ctx: CGContext, w: CGFloat, h: CGFloat, t: Double, seed: UInt64, brightness: CGFloat) {
        // 手ぶれでずらしても端が空かないよう、背景は大きめに塗る
        ctx.setFillColor(color(hue: SyntheticTimeline.hash01(seed, 7) + t * 0.01, saturation: 0.45, brightness: 0.55 * brightness))
        ctx.fill(CGRect(x: -w * 0.25, y: -h * 0.25, width: w * 1.5, height: h * 1.5))
        let side = min(w, h)
        for i in 0..<4 {
            let phase = SyntheticTimeline.hash01(seed, UInt64(100 + i)) * 2 * Double.pi
            let speed = 0.6 + SyntheticTimeline.hash01(seed, UInt64(200 + i)) * 1.2
            let x = w * CGFloat(0.5 + 0.38 * sin(t * speed + phase))
            let y = h * CGFloat(0.5 + 0.38 * cos(t * speed * 0.8 + phase * 1.3))
            let r = side * CGFloat(0.07 + 0.05 * Double(i) / 3)
            ctx.setFillColor(color(hue: SyntheticTimeline.hash01(seed, UInt64(300 + i)), saturation: 0.8, brightness: 0.95 * brightness))
            ctx.fillEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
        }
    }

    private static func drawCuts(_ ctx: CGContext, w: CGFloat, h: CGFloat, local: Double, index: Int, seed: UInt64) {
        let shot = UInt64(max(0, index)) &* 1000 &+ UInt64(max(0, Int(local / 2)))
        let shotTime = local.truncatingRemainder(dividingBy: 2)
        ctx.setFillColor(color(hue: SyntheticTimeline.hash01(seed &+ 3, shot), saturation: 0.6,
                               brightness: CGFloat(0.35 + 0.5 * SyntheticTimeline.hash01(seed &+ 5, shot))))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        // 縞模様(場面ごとに向きと本数が変わる)
        let stripes = 3 + Int(SyntheticTimeline.hash01(seed &+ 9, shot) * 5)
        ctx.setFillColor(color(hue: SyntheticTimeline.hash01(seed &+ 4, shot) + 0.5, saturation: 0.5, brightness: 0.8))
        for s in 0..<stripes where s % 2 == 0 {
            let band = h / CGFloat(stripes)
            ctx.fill(CGRect(x: 0, y: CGFloat(s) * band, width: w, height: band * 0.35))
        }
        // ゆっくり大きくなる四角
        let zoom = CGFloat(1 + 0.15 * shotTime)
        let rw = w * 0.35 * zoom
        let rh = h * 0.2 * zoom
        let cx = w * CGFloat(0.25 + 0.5 * SyntheticTimeline.hash01(seed &+ 6, shot))
        let cy = h * CGFloat(0.25 + 0.5 * SyntheticTimeline.hash01(seed &+ 8, shot))
        ctx.setFillColor(color(hue: SyntheticTimeline.hash01(seed &+ 10, shot), saturation: 0.9, brightness: 0.95))
        ctx.fill(CGRect(x: cx - rw / 2, y: cy - rh / 2, width: rw, height: rh))
    }

    private static func drawLabel(_ ctx: CGContext, w: CGFloat, h: CGFloat, text: String) {
        let size = max(12, min(w, h) * 0.03)
        ctx.saveGState()
        // UIKit の文字は左上が原点なので、上下を反転してから描く
        ctx.translateBy(x: 0, y: h)
        ctx.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(ctx)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedSystemFont(ofSize: size, weight: .bold),
            .foregroundColor: UIColor.white
        ]
        let string = text as NSString
        let textSize = string.size(withAttributes: attributes)
        let origin = CGPoint(x: size, y: size * 2)
        UIColor(white: 0, alpha: 0.55).setFill()
        UIRectFill(CGRect(x: origin.x - size * 0.3, y: origin.y - size * 0.2,
                          width: textSize.width + size * 0.6, height: textSize.height + size * 0.4))
        string.draw(at: origin, withAttributes: attributes)
        UIGraphicsPopContext()
        ctx.restoreGState()
    }
}

// MARK: - 音声

private final class AudioChunkProducer: SampleProducer, @unchecked Sendable {
    private let input: AVAssetWriterInput
    private let format: CMAudioFormatDescription
    private let totalFrames: Int
    private let sampleRate: Int
    private let chunk = 4096
    private let sample: (Double) -> Float
    private var position = 0

    init(input: AVAssetWriterInput, duration: Double, sampleRate: Int, sample: @escaping (Double) -> Float) throws {
        var description = AudioStreamBasicDescription(
            mSampleRate: Float64(sampleRate),
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: 2,
            mFramesPerPacket: 1,
            mBytesPerFrame: 2,
            mChannelsPerFrame: 1,
            mBitsPerChannel: 16,
            mReserved: 0)
        var format: CMAudioFormatDescription?
        let status = CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &description,
                                                    layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
                                                    extensions: nil, formatDescriptionOut: &format)
        guard status == noErr, let format else { throw SyntheticFootageError.audioFormat(status) }
        self.input = input
        self.format = format
        self.sampleRate = sampleRate
        self.totalFrames = max(1, Int(duration * Double(sampleRate)))
        self.sample = sample
    }

    func appendNext() -> Bool {
        guard position < totalFrames else { return false }
        let count = min(chunk, totalFrames - position)
        var pcm = [Int16](repeating: 0, count: count)
        let rate = Double(sampleRate)
        for i in 0..<count {
            let value = max(-1, min(1, sample(Double(position + i) / rate)))
            pcm[i] = Int16(value * 30_000)
        }
        let bytes = count * MemoryLayout<Int16>.size
        var block: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil,
                                                        blockLength: bytes, blockAllocator: kCFAllocatorDefault,
                                                        customBlockSource: nil, offsetToData: 0, dataLength: bytes,
                                                        flags: 0, blockBufferOut: &block)
        guard status == kCMBlockBufferNoErr, let block else { return false }
        status = pcm.withUnsafeBytes { raw -> OSStatus in
            guard let address = raw.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(with: address, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes)
        }
        guard status == kCMBlockBufferNoErr else { return false }
        var sampleBuffer: CMSampleBuffer?
        status = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format, sampleCount: count,
            presentationTimeStamp: CMTime(value: CMTimeValue(position), timescale: CMTimeScale(sampleRate)),
            packetDescriptions: nil, sampleBufferOut: &sampleBuffer)
        guard status == noErr, let sampleBuffer, input.append(sampleBuffer) else { return false }
        position += count
        return true
    }
}

enum SyntheticSoundSynth {
    static func clipSample(sounds: [(kind: SyntheticSound, seconds: Double)], seed: UInt64, t: Double) -> Float {
        let segment = SyntheticTimeline.segment(sounds, at: t)
        let noise = (SyntheticTimeline.hash01(seed &+ 77, UInt64(max(0, t * 44_100))) - 0.5) * 0.004
        switch segment.kind {
        case .silence:
            return Float(noise)
        case .tones:
            let period = 0.8
            let on = 0.35
            let k = floor(segment.local / period)
            let phase = segment.local - k * period
            guard phase < on else { return Float(noise) }
            let frequencies = [440.0, 660.0, 880.0, 550.0]
            let frequency = frequencies[Int(k) % frequencies.count]
            let ramp = min(1, phase / 0.01, (on - phase) / 0.01)
            return Float(0.35 * ramp * sin(2 * Double.pi * frequency * t) + noise)
        case .speechLike:
            return Float(speech(seed: seed, local: segment.local, t: t) + noise)
        }
    }

    /// 声のような音: 基本周波数 130 Hz 前後の倍音を母音らしい山で重み付けし、1 秒に 4.5 音節の抑揚と 0.5 秒の息つぎを付ける
    private static func speech(seed: UInt64, local: Double, t: Double) -> Double {
        let phrase = 2.6
        let pause = 0.5
        let cycle = phrase + pause
        let phraseIndex = floor(local / cycle)
        let inPhrase = local - phraseIndex * cycle
        guard inPhrase < phrase else { return 0 }
        let syllablePosition = inPhrase * 4.5
        let syllable = floor(syllablePosition)
        let syllablePhase = syllablePosition - syllable
        let envelope = pow(max(0, sin(Double.pi * syllablePhase)), 0.7)

        let w = 2 * Double.pi * 0.7
        let f0 = 130 + 25 * sin(w * t)
        let theta = 2 * Double.pi * (130 * t - (25 / w) * cos(w * t))
        let vowels: [(Double, Double)] = [(700, 1200), (300, 2300), (500, 900), (400, 1900)]
        let pick = SyntheticTimeline.hash01(seed &+ 31, UInt64(phraseIndex * 100 + syllable))
        let (f1, f2) = vowels[min(vowels.count - 1, Int(pick * Double(vowels.count)))]
        var sum = 0.0
        var weights = 0.0
        for k in 1...8 {
            let f = Double(k) * f0
            let a = exp(-pow((f - f1) / 180, 2)) + 0.6 * exp(-pow((f - f2) / 260, 2)) + 0.08
            sum += a * sin(Double(k) * theta)
            weights += a
        }
        var value = 0.5 * envelope * sum / max(weights, 0.001)
        if syllablePhase < 0.12 {
            // 子音のような短い息の音
            value += (SyntheticTimeline.hash01(seed &+ 41, UInt64(max(0, t * 44_100))) - 0.5) * 0.18
        }
        return value
    }

    /// 120 BPM のキック(拍)・裏拍のハイハット・小さな和音
    static func musicSample(t: Double) -> Float {
        let beat = 0.5
        let local = t.truncatingRemainder(dividingBy: beat)
        let kick = sin(2 * Double.pi * 55 * local * (1 + 2 * exp(-local * 30))) * exp(-local * 14) * 0.7
        let offbeat = (t + beat / 2).truncatingRemainder(dividingBy: beat)
        let hat = offbeat < 0.04
            ? (SyntheticTimeline.hash01(99, UInt64(max(0, t * 44_100))) - 0.5) * 0.25 * exp(-offbeat * 90)
            : 0
        let pad = 0.05 * (sin(2 * Double.pi * 220 * t) + sin(2 * Double.pi * 261.63 * t) + sin(2 * Double.pi * 329.63 * t))
        return Float(kick + hat + pad)
    }
}

// MARK: - 素材のセット

/// 合成した素材の置き場所(1 回の実行の中で使い回す)
actor FootageLibrary {
    static let shared = FootageLibrary()

    private var cache: [String: URL] = [:]
    private var music: URL?
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("AutoEditFootage", isDirectory: true)

    /// 約 3 分(6 本・24〜40 秒・縦横まじり。うち 2 本は声なし)
    func shortSet() async throws -> [URL] {
        try await clips(Self.shortSpecs)
    }

    /// 約 8 分(shortSet + 720p の 6 本・40〜60 秒)
    func longSet() async throws -> [URL] {
        try await clips(Self.shortSpecs + Self.extraSpecs)
    }

    /// BGM の代わりの曲(150 秒)
    func musicFile() async throws -> URL {
        if let music { return music }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("synthetic-beat-120bpm.m4a")
        try await SyntheticFootage.writeMusic(duration: 150, to: url)
        music = url
        return url
    }

    /// 素材の説明(結果の表に載せる)
    static func describe(_ urls: [URL]) -> String {
        let specs = Dictionary(uniqueKeysWithValues: (shortSpecs + extraSpecs).map { ($0.name, $0) })
        let parts = urls.map { url -> String in
            let name = url.deletingPathExtension().lastPathComponent
            guard let spec = specs[name] else { return name }
            return "\(name) \(Int(spec.duration))s \(spec.orientationLabel)"
        }
        return parts.joined(separator: ", ")
    }

    private func clips(_ specs: [SyntheticClipSpec]) async throws -> [URL] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var urls: [URL] = []
        for spec in specs {
            if let url = cache[spec.name] {
                urls.append(url)
                continue
            }
            let url = directory.appendingPathComponent("\(spec.name).mov")
            let started = Date()
            try await SyntheticFootage.writeClip(spec, to: url)
            print("AUTO-EDIT generated \(spec.name).mov (\(Int(spec.duration))s, \(spec.orientationLabel)) in \(String(format: "%.1f", Date().timeIntervalSince(started)))s")
            cache[spec.name] = url
            urls.append(url)
        }
        return urls
    }

    private static let visualPattern: [(kind: SyntheticVisual, seconds: Double)] = [
        (.moving, 6), (.cuts, 6), (.shaky, 4), (.dark, 4), (.flat, 3)
    ]
    private static let talkPattern: [(kind: SyntheticSound, seconds: Double)] = [
        (.speechLike, 7), (.silence, 3), (.tones, 4), (.speechLike, 5), (.silence, 2)
    ]
    /// 声の無いクリップ(風景・B ロールのつもり)
    private static let ambientPattern: [(kind: SyntheticSound, seconds: Double)] = [
        (.silence, 5), (.tones, 6), (.silence, 4)
    ]

    private static func rotated<T>(_ list: [T], by n: Int) -> [T] {
        guard !list.isEmpty else { return list }
        let k = ((n % list.count) + list.count) % list.count
        return Array(list[k...]) + Array(list[..<k])
    }

    private static let shortSpecs: [SyntheticClipSpec] = {
        let durations: [Double] = [24, 36, 28, 40, 22, 30]
        return durations.enumerated().map { item -> SyntheticClipSpec in
            let i = item.offset
            let duration = item.element
            let portrait = i % 2 == 0
            return SyntheticClipSpec(name: "S\(i + 1)",
                                     width: portrait ? 1080 : 1920,
                                     height: portrait ? 1920 : 1080,
                                     duration: duration,
                                     visuals: FootageLibrary.rotated(FootageLibrary.visualPattern, by: i),
                                     sounds: i >= 4 ? FootageLibrary.rotated(FootageLibrary.ambientPattern, by: i)
                                         : FootageLibrary.rotated(FootageLibrary.talkPattern, by: i),
                                     seed: UInt64(1000 + i * 17))
        }
    }()

    private static let extraSpecs: [SyntheticClipSpec] = {
        let durations: [Double] = [40, 45, 50, 55, 50, 60]
        return durations.enumerated().map { item -> SyntheticClipSpec in
            let i = item.offset
            let duration = item.element
            let portrait = i % 2 == 1
            return SyntheticClipSpec(name: "L\(i + 1)",
                                     width: portrait ? 720 : 1280,
                                     height: portrait ? 1280 : 720,
                                     duration: duration,
                                     visuals: FootageLibrary.rotated(FootageLibrary.visualPattern, by: i + 2),
                                     sounds: i % 3 == 2 ? FootageLibrary.rotated(FootageLibrary.ambientPattern, by: i)
                                         : FootageLibrary.rotated(FootageLibrary.talkPattern, by: i + 1),
                                     seed: UInt64(5000 + i * 29))
        }
    }()
}
