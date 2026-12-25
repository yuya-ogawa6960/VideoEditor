import AVFoundation
import CoreImage
import Foundation

/// AI カットで AI に見せる絵と音から、利用者が隠したもの(モザイクをかけた所・消した音)を取り除くための情報。
/// 送るのは元の素材から作った小さな動画・静止画なので、作品の上に置いたモザイクは、元の絵の同じ所を塗りつぶして写す
struct AICutPrivacy {
    /// 塗りつぶす所を調べる間隔(元素材の秒)
    private static let step = 0.1
    /// 静止画は前後 0.3 秒ずれたコマが返ることがあり、顔も動くので、この数だけ前後の時刻の範囲も塗る
    private static let reach = 4

    /// step ごとの番号 → 塗りつぶす範囲(元の絵の割合。左上原点)
    private var boxes: [Int: [CGRect]] = [:]
    /// クリップの音を消してある(keptAudio の所のほかは、音を抜いて送る)
    private(set) var dropsAudio = false
    /// 音を消したクリップで、分けた音声(同じ素材の音)として作品に残っている所(元素材の秒。重なりなし・時刻順)
    private(set) var keptAudio: [ClosedRange<Double>] = []

    var hidesPicture: Bool { !boxes.isEmpty }

    init(clip: Clip, placement: ClipPlacement?, snapshot: ProjectSnapshot) {
        let silent = clip.isMuted || clip.audio.volume <= 0.001 || snapshot.audio.originalVolume <= 0.001
        guard let placement else {
            dropsAudio = silent
            return
        }
        if silent {
            dropsAudio = true
            keptAudio = Self.keptAudio(of: clip, narration: snapshot.narration)
        }
        let mosaics = snapshot.textClips.filter { $0.isMosaic && $0.end > placement.start && $0.start < placement.end }
        guard !mosaics.isEmpty else { return }
        let canvas = CompositionBuilder.renderSize(for: snapshot, purpose: .preview)
        guard canvas.width > 1, canvas.height > 1 else { return }
        let first = Self.slot(clip.startTime)
        let last = max(first, Self.slot(clip.endTime))
        for index in first...last {
            let source = min(max(Double(index) * Self.step, clip.startTime), clip.endTime)
            let time = placement.start + clip.outputOffset(atSourceTime: source)
            let rects: [CGRect] = mosaics.compactMap { mosaic in
                guard time >= mosaic.start - Self.step, time <= mosaic.end + Self.step else { return nil }
                let inside = min(max(time, mosaic.start), mosaic.end)
                return Self.sourceRect(of: mosaic, at: inside, sourceTime: source, clip: clip, canvas: canvas,
                                       scaling: snapshot.canvas.scaling)
            }
            if !rects.isEmpty { boxes[index] = rects }
        }
    }

    private static func slot(_ time: Double) -> Int { Int((time / step).rounded()) }

    /// 音を消したクリップの使う範囲のうち、分けた音声として作品に残っている所。
    /// 前は、同じ時間に何か分けた音声が鳴っているだけで全部の音を送っていた
    /// (別の動画の音声や、一部を切って消したあとの残りでも、消したはずの声が送られていた)
    static func keptAudio(of clip: Clip, narration: [NarrationClip]) -> [ClosedRange<Double>] {
        let ranges: [ClosedRange<Double>] = narration.compactMap { part in
            guard part.track != nil, part.url == clip.url, part.effectiveVolume > 0.001 else { return nil }
            let start = max(part.sourceStart, clip.startTime)
            let end = min(part.sourceEnd, clip.endTime)
            return end - start > 0.01 ? start...end : nil
        }
        var merged: [ClosedRange<Double>] = []
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound...max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    /// 画面の上のモザイクの範囲を、元の絵の割合(左上原点)に写す
    private static func sourceRect(of mosaic: TextClip, at time: Double, sourceTime: Double, clip: Clip,
                                   canvas: CGSize, scaling: ScalingMode) -> CGRect? {
        let full = CGRect(x: 0, y: 0, width: 1, height: 1)
        // 別のアングルを映している所は、送る絵(メインのカメラ)のどこに顔があるかわからないので、全部を塗る
        if clip.multicam.isActive, clip.multicam.angleIndex(at: sourceTime) > 0 { return full }
        guard let placed = mosaic.mosaicPlacement(at: time, in: canvas) else { return nil }
        let toCanvas = ClipCanvasMapping.transform(clip: clip, sourceTime: sourceTime, canvasSize: canvas, scaling: scaling)
        guard abs(toCanvas.a * toCanvas.d - toCanvas.b * toCanvas.c) > 0.000_001 else { return full }
        let back = toCanvas.inverted()
        let center = CGPoint(x: placed.rect.midX, y: placed.rect.midY)
        let angle = CGFloat(placed.rotation) * .pi / 180
        var box = CGRect.null
        for (sx, sy) in [(-0.5, -0.5), (0.5, -0.5), (0.5, 0.5), (-0.5, 0.5)] as [(CGFloat, CGFloat)] {
            let dx = placed.rect.width * sx
            let dy = placed.rect.height * sy
            let x = center.x + dx * cos(angle) - dy * sin(angle)
            let y = center.y + dx * sin(angle) + dy * cos(angle)
            let point = CGPoint(x: x / canvas.width, y: y / canvas.height).applying(back)
            box = box.union(CGRect(origin: point, size: CGSize(width: 0.0001, height: 0.0001)))
        }
        let visible = box.insetBy(dx: -0.01, dy: -0.01).intersection(full)
        return visible.isNull || visible.isEmpty ? nil : visible
    }

    /// 元素材の時刻 source で塗りつぶす範囲(元の絵の割合。左上原点)
    func rects(at source: Double) -> [CGRect] {
        guard hidesPicture else { return [] }
        let index = Self.slot(source)
        return ((index - Self.reach)...(index + Self.reach)).flatMap { boxes[$0] ?? [] }
    }

    /// 写真のクリップ用: 出ている間のどこかで塗りつぶす範囲の全部
    var allRects: [CGRect] { boxes.values.flatMap { $0 } }

    /// 絵の rects の所を塗りつぶす
    static func cover(_ image: CGImage, rects: [CGRect]) -> CGImage? {
        guard !rects.isEmpty else { return image }
        let width = image.width
        let height = image.height
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 0.35, green: 0.35, blue: 0.35, alpha: 1))
        for rect in rects {
            context.fill(CGRect(x: rect.minX * CGFloat(width), y: (1 - rect.maxY) * CGFloat(height),
                                width: rect.width * CGFloat(width), height: rect.height * CGFloat(height)))
        }
        return context.makeImage()
    }

    /// 送る動画を作るときに、コマごとに塗りつぶす合成(塗る所が無ければ nil)
    func videoComposition(for asset: AVAsset) async throws -> AVVideoComposition? {
        guard hidesPicture else { return nil }
        let privacy = self
        return try await AVMutableVideoComposition.videoComposition(with: asset) { request in
            let extent = request.sourceImage.extent
            var image = request.sourceImage
            for rect in privacy.rects(at: request.compositionTime.seconds) {
                let area = CGRect(x: extent.minX + rect.minX * extent.width,
                                  y: extent.minY + (1 - rect.maxY) * extent.height,
                                  width: rect.width * extent.width, height: rect.height * extent.height)
                image = CIImage(color: CIColor(red: 0.35, green: 0.35, blue: 0.35)).cropped(to: area).composited(over: image)
            }
            request.finish(with: image.cropped(to: extent), context: nil)
        }
    }

    /// 送る動画の音を消す設定(消さないなら nil)。分けた音声として残っている所だけは鳴らす
    func audioMix(for asset: AVAsset) async throws -> AVAudioMix? {
        guard dropsAudio else { return nil }
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { return nil }
        let mix = AVMutableAudioMix()
        mix.inputParameters = tracks.map { track in
            let parameters = AVMutableAudioMixInputParameters(track: track)
            parameters.setVolume(0, at: .zero)
            for range in keptAudio {
                parameters.setVolume(1, at: CMTime(seconds: range.lowerBound, preferredTimescale: 600))
                parameters.setVolume(0, at: CMTime(seconds: range.upperBound, preferredTimescale: 600))
            }
            return parameters
        }
        return mix
    }
}
