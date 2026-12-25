import Foundation
import CoreGraphics
import ImageIO

// =====================================================================
// モザイク / ぼかし。
// テキストレイヤー(TextClip)の 1 種類として持つ(mosaic が nil でなければモザイク)。
// 時間・位置(center)・大きさ(scale)・キーフレーム・トラッキング・タイムライン・保存は
// テキストの仕組みをそのまま使う。幅は widthRatio(画面幅に対する比率)、高さは heightRatio。
// =====================================================================

enum MosaicKind: String, CaseIterable, Identifiable {
    /// 四角いブロックのモザイク
    case pixelate
    /// ぼかし
    case blur

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .pixelate: return String(localized: "モザイク")
        case .blur: return String(localized: "ぼかし")
        }
    }
}

enum MosaicShape: String, CaseIterable, Identifiable {
    case ellipse
    case rectangle

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .ellipse: return String(localized: "楕円")
        case .rectangle: return String(localized: "四角")
        }
    }
}

struct MosaicStyle: Equatable {
    var kind: MosaicKind = .pixelate
    var shape: MosaicShape = .ellipse
    /// 強さ 0...1(モザイクの粗さ / ぼかしの強さ)
    var strength: Double = 0.5
    /// 高さ(画面の高さに対する比率)。幅は TextClip.widthRatio
    var heightRatio: Double = 0.22
    /// 重ねた素材(B ロール・ワイプ・写真など V2 以上)の上にもかける。false なら V1 の映像だけ(オーバーレイの下)。
    /// 新しく置くモザイクは true(V2 に映った顔も隠れるように)。前の版で作ったモザイク(保存に無い)は false のまま
    var coversOverlays: Bool = true
}

extension TextClip {
    var isMosaic: Bool { mosaic != nil }

    /// 再生位置 time のモザイクの範囲(左上原点、size の座標。回転前)。キーフレームを反映する
    func mosaicRect(at time: Double, in size: CGSize) -> CGRect? {
        mosaicPlacement(at: time, in: size)?.rect
    }

    /// 再生位置 time のモザイクの範囲と回転(度、時計回りが正)
    func mosaicPlacement(at time: Double, in size: CGSize) -> (rect: CGRect, rotation: Double)? {
        guard let mosaic else { return nil }
        var c = center
        var s = scale
        var r = rotation
        if !keyframes.isEmpty {
            let fallback = KeyframeInterpolator.Value(center: center, scale: scale,
                                                      rotation: rotation, opacity: opacity)
            let v = KeyframeInterpolator.value(at: time - start, keyframes: keyframes, fallback: fallback)
            c = v.center
            s = v.scale
            r = v.rotation
        }
        let factor: CGFloat = CGFloat(max(0.05, s))
        let w: CGFloat = CGFloat(max(0.02, widthRatio)) * size.width * factor
        let h: CGFloat = CGFloat(max(0.02, mosaic.heightRatio)) * size.height * factor
        let cx: CGFloat = CGFloat(c.x) * size.width
        let cy: CGFloat = CGFloat(c.y) * size.height
        return (CGRect(x: cx - w / 2, y: cy - h / 2, width: w, height: h), r)
    }

    /// 画面の点 point(左上原点、size の座標)が、time のときこのモザイクの中にあるか(形と回転も見る)
    func mosaicCovers(_ point: CGPoint, at time: Double, in size: CGSize) -> Bool {
        guard let mosaic, let placement = mosaicPlacement(at: time, in: size),
              placement.rect.width > 0, placement.rect.height > 0 else { return false }
        // 回転を戻した座標で比べる(回転は時計回りが正。y は下向き)
        let angle = placement.rotation.isFinite ? CGFloat(-placement.rotation * Double.pi / 180) : 0
        let dx = point.x - placement.rect.midX
        let dy = point.y - placement.rect.midY
        let x = (dx * cos(angle) - dy * sin(angle)) / (placement.rect.width / 2)
        let y = (dx * sin(angle) + dy * cos(angle)) / (placement.rect.height / 2)
        switch mosaic.shape {
        case .rectangle: return abs(x) <= 1 && abs(y) <= 1
        case .ellipse: return x * x + y * y <= 1
        }
    }

    /// モザイクの from〜to(作品の秒)だけを取り出し、newStart〜newEnd に置いたもの。map は元の時刻 → 新しい時刻
    func mosaicSlice(from: Double, to: Double, newStart: Double, newEnd: Double, map: (Double) -> Double) -> TextClip {
        var out = self
        out.start = newStart
        out.duration = max(0.001, newEnd - newStart)
        guard !keyframes.isEmpty else { return out }
        let fallback = KeyframeInterpolator.Value(center: center, scale: scale, rotation: rotation, opacity: opacity)
        // 両端と、間のキー。なめらかな動きのキーは、途中で切っても同じ動きになるよう細かく取り直す
        var times: [Double] = [from, to] + keyframes.map { start + $0.time }.filter { $0 > from + 0.001 && $0 < to - 0.001 }
        if keyframes.contains(where: { $0.easing != .linear }) {
            times += stride(from: from + 0.1, to: to - 0.05, by: 0.1)
        }
        out.keyframes = times.sorted().map { time in
            let v = KeyframeInterpolator.value(at: time - start, keyframes: keyframes, fallback: fallback)
            return Keyframe(time: min(max(map(time) - newStart, 0), out.duration), center: v.center, scale: v.scale,
                            rotation: v.rotation, opacity: v.opacity, easing: .linear)
        }
        return out
    }

    /// 回転したモザイクの範囲が画面(size)からはみ出さないように直す。
    /// 大きすぎるときは縦横比のまま縮め(scale)、はみ出した分は内側へ寄せる(center)。モザイク以外は何もしない
    mutating func keepMosaicInside(_ size: CGSize) {
        guard let mosaic, size.width > 1, size.height > 1 else { return }
        let canvasWidth = Double(size.width)
        let canvasHeight = Double(size.height)
        let angle = rotation.isFinite ? rotation * Double.pi / 180 : 0
        let cosine = abs(cos(angle))
        let sine = abs(sin(angle))
        let factor = max(scale, 0.01)
        let width = max(0.02, widthRatio) * canvasWidth * factor
        let height = max(0.02, mosaic.heightRatio) * canvasHeight * factor
        var boundsWidth = width * cosine + height * sine
        var boundsHeight = width * sine + height * cosine
        let shrink = min(1, canvasWidth / max(boundsWidth, 0.000_001), canvasHeight / max(boundsHeight, 0.000_001))
        if shrink < 1 {
            scale = factor * shrink
            boundsWidth *= shrink
            boundsHeight *= shrink
        }
        let halfX = min(0.5, boundsWidth / 2 / canvasWidth)
        let halfY = min(0.5, boundsHeight / 2 / canvasHeight)
        center = NormalizedPoint(x: min(max(center.x, halfX), 1 - halfX),
                                 y: min(max(center.y, halfY), 1 - halfY))
    }

    /// 新しいモザイク(画面中央、表示 3 秒)
    static func newMosaic(start: Double, duration: Double = 3) -> TextClip {
        var clip = TextClip(text: String(localized: "モザイク"), start: start)
        clip.duration = duration
        clip.widthRatio = 0.3
        clip.mosaic = MosaicStyle()
        return clip
    }
}

// MARK: - 比率・収め方を変えたときの置き直し

/// モザイクは画面(キャンバス)に対する割合で位置と大きさを持つので、作品の比率・収め方を変えたり、
/// 「SNS パック」で別の向きの 1 本を作ったりすると、映像だけが動いてモザイクが顔から外れていた。
/// 変える前と後で、その時刻に映っている V1 のクリップの同じ点に来るように置き直す(ClipCanvasMapping)。
/// 重ねた素材の上にかけるモザイクは、その素材の絵の同じ点に来るように置き直す(枠は同じ割合のままでも、
/// 中の絵は素材の縦横比のまま収まるので、顔の位置は動く。前は画面に対する位置のままで、顔から外れていた)
enum MosaicRemap {
    static func remapped(_ clips: [TextClip], from before: ProjectSnapshot, to after: ProjectSnapshot) -> [TextClip] {
        guard clips.contains(where: { $0.isMosaic }), !before.clips.isEmpty else { return clips }
        let oldSize = CompositionBuilder.renderSize(for: before, purpose: .preview)
        let newSize = CompositionBuilder.renderSize(for: after, purpose: .preview)
        guard oldSize.width > 1, oldSize.height > 1, newSize.width > 1, newSize.height > 1 else { return clips }
        let oldAspect = Double(oldSize.width / oldSize.height)
        let newAspect = Double(newSize.width / newSize.height)
        if abs(oldAspect - newAspect) < 0.001, before.canvas.scaling == after.canvas.scaling { return clips }
        let layout = CompositionBuilder.timelineLayout(for: before)
        let context = Context(snapshot: before, layout: layout, oldSize: oldSize, newSize: newSize,
                              newScaling: after.canvas.scaling, newOverlays: after.overlays)
        return clips.map { clip in
            guard clip.isMosaic else { return clip }
            return remapped(clip, context: context)
        }
    }

    private struct Context {
        let snapshot: ProjectSnapshot
        let layout: [ClipPlacement]
        let oldSize: CGSize
        let newSize: CGSize
        let newScaling: ScalingMode
        let newOverlays: [OverlayClip]
    }

    /// モザイクが、time のとき重ねた素材 overlay の絵の上にあるか
    static func lies(_ mosaic: TextClip, on overlay: OverlayClip, at time: Double, snapshot: ProjectSnapshot) -> Bool {
        let size = CompositionBuilder.renderSize(for: snapshot, purpose: .preview)
        guard let rect = mosaic.mosaicRect(at: time, in: CGSize(width: 1, height: 1)) else { return false }
        return OverlayCanvasMapping.contains(NormalizedPoint(x: Double(rect.midX), y: Double(rect.midY)),
                                             overlay: overlay, time: time, canvasSize: size)
    }

    /// 重ねた素材の絵に合わせた置き直し(素材の上に無ければ nil)
    private static func remappedOnOverlay(_ clip: TextClip, at baseTime: Double, context: Context) -> TextClip? {
        let point = clip.mosaicRect(at: baseTime, in: CGSize(width: 1, height: 1))
            .map { NormalizedPoint(x: Double($0.midX), y: Double($0.midY)) } ?? clip.center
        // 重なっているときは、いちばん小さく映っているもの(ワイプ)に付ける
        let under = context.snapshot.overlays
            .filter { OverlayCanvasMapping.contains(point, overlay: $0, time: baseTime, canvasSize: context.oldSize) }
            .min { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
        guard let old = under, let new = context.newOverlays.first(where: { $0.id == old.id }) else { return nil }
        func change(at time: Double) -> (move: CGAffineTransform, sx: Double, sy: Double)? {
            guard let a = OverlayCanvasMapping.placement(old, at: time, canvasSize: context.oldSize),
                  let b = OverlayCanvasMapping.placement(new, at: time, canvasSize: context.newSize) else { return nil }
            let ratio = b.scale / a.scale
            return (a.transform.inverted().concatenating(b.transform),
                    ratio * Double(context.oldSize.width / context.newSize.width),
                    ratio * Double(context.oldSize.height / context.newSize.height))
        }
        guard let base = change(at: baseTime), base.sx > 0.0001, base.sy > 0.0001 else { return nil }
        var out = clip
        out.center = apply(base.move, to: clip.center)
        out.widthRatio = clip.widthRatio * base.sx
        out.mosaic?.heightRatio = (clip.mosaic?.heightRatio ?? 0.22) * base.sy
        out.keyframes = clip.keyframes.map { key in
            var k = key
            let c = change(at: clip.start + key.time) ?? base
            k.center = apply(c.move, to: key.center)
            k.scale = key.scale * c.sx / base.sx
            return k
        }
        return out
    }

    private static func remapped(_ clip: TextClip, context: Context) -> TextClip {
        let baseTime = clip.start + min(0.05, max(0, clip.duration) / 2)
        if clip.mosaic?.coversOverlays ?? false,
           let moved = remappedOnOverlay(clip, at: baseTime, context: context) {
            return moved
        }
        guard let base = mapping(at: baseTime, context: context) else { return clip }
        let baseSX = Double(hypot(base.a, base.b))
        let baseSY = Double(hypot(base.c, base.d))
        guard baseSX > 0.0001, baseSY > 0.0001 else { return clip }
        var out = clip
        out.center = apply(base, to: clip.center)
        out.widthRatio = clip.widthRatio * baseSX
        out.mosaic?.heightRatio = (clip.mosaic?.heightRatio ?? 0.22) * baseSY
        out.keyframes = clip.keyframes.map { key in
            var k = key
            let m = mapping(at: clip.start + key.time, context: context) ?? base
            k.center = apply(m, to: key.center)
            // 幅・高さは基準の時刻の倍率で直したので、キーの大きさは基準との比だけ掛ける
            k.scale = key.scale * Double(hypot(m.a, m.b)) / baseSX
            return k
        }
        return out
    }

    /// time に映っている V1 のクリップで、古いキャンバス → 元の絵 → 新しいキャンバス の変換(クリップが無ければ nil)
    private static func mapping(at time: Double, context: Context) -> CGAffineTransform? {
        var found: Int?
        for (i, placement) in context.layout.enumerated() where time >= placement.start - 0.0005 && time < placement.end {
            found = i
        }
        guard let i = found, i < context.snapshot.clips.count else { return nil }
        let clip = context.snapshot.clips[i]
        let source = clip.sourceTime(atOutputOffset: max(0, time - context.layout[i].start))
        let old = ClipCanvasMapping.transform(clip: clip, sourceTime: source, canvasSize: context.oldSize,
                                              scaling: context.snapshot.canvas.scaling)
        let new = ClipCanvasMapping.transform(clip: clip, sourceTime: source, canvasSize: context.newSize,
                                              scaling: context.newScaling)
        return old.inverted().concatenating(new)
    }

    private static func apply(_ t: CGAffineTransform, to p: NormalizedPoint) -> NormalizedPoint {
        let q = CGPoint(x: CGFloat(p.x), y: CGFloat(p.y)).applying(t)
        return NormalizedPoint(x: min(max(Double(q.x), -1), 2), y: min(max(Double(q.y), -1), 2))
    }
}

/// 重ねた素材(V2 以上)の絵 → 画面 の対応(OverlayRenderer.image と同じ置き方)
enum OverlayCanvasMapping {
    /// 絵の割合(左上原点 0...1。ゆっくりズームの間は、そのとき映している範囲の割合)→ 画面の割合(左上原点)。
    /// scale は絵の 1 ピクセルの画面での大きさ
    static func placement(_ o: OverlayClip, at time: Double, canvasSize: CGSize) -> (transform: CGAffineTransform, scale: Double)? {
        var content = o.displaySize
        let local = min(max(time - o.start, 0), max(o.duration, 0))
        let usesParallax = o.isImage && o.parallax.enabled
        if o.kenBurns.enabled, !usesParallax {
            let crop = o.kenBurns.crop(at: o.duration > 0 ? local / o.duration : 0).clamped()
            content.width *= CGFloat(crop.width)
            content.height *= CGFloat(crop.height)
        }
        guard content.width >= 1, content.height >= 1, canvasSize.width > 1, canvasSize.height > 1 else { return nil }
        var frame = o.frame.rect(in: canvasSize)
        var rotation = o.rotation
        if !o.keyframes.isEmpty {
            let fallback = KeyframeInterpolator.Value(center: NormalizedPoint(x: o.frame.midX, y: o.frame.midY),
                                                      scale: 1, rotation: o.rotation, opacity: o.opacity)
            let v = KeyframeInterpolator.value(at: time - o.start, keyframes: o.keyframes, fallback: fallback)
            let w = frame.width * CGFloat(max(0.01, v.scale))
            let h = frame.height * CGFloat(max(0.01, v.scale))
            frame = CGRect(x: CGFloat(v.center.x) * canvasSize.width - w / 2,
                           y: CGFloat(v.center.y) * canvasSize.height - h / 2, width: w, height: h)
            rotation = v.rotation
        }
        guard frame.width >= 1, frame.height >= 1 else { return nil }
        // 枠の中央に置く点(VideoCompositor の contentFocus と同じ条件)
        var focus: NormalizedPoint?
        if o.fit == .fill, !o.kenBurns.enabled, !usesParallax {
            if o.reframe.isActive, !o.isImage {
                focus = o.reframe.center(at: o.sourceStart + local * o.speed)
            } else if o.contentZoom > 1.001 || abs(o.contentCenter.x - 0.5) > 0.0005 || abs(o.contentCenter.y - 0.5) > 0.0005 {
                focus = o.contentCenter
            }
        }
        let scale: CGFloat
        if o.fit == .fill {
            scale = max(frame.width / content.width, frame.height / content.height)
                * (focus != nil ? CGFloat(min(max(o.contentZoom, 1), 4)) : 1)
        } else {
            scale = min(frame.width / content.width, frame.height / content.height)
        }
        guard scale.isFinite, scale > 0 else { return nil }
        let width = content.width * scale
        let height = content.height * scale
        var x = frame.midX - width / 2
        var y = frame.midY - height / 2
        if let focus {
            x = min(max(frame.midX - CGFloat(min(max(focus.x, 0), 1)) * width, frame.maxX - width), frame.minX)
            y = min(max(frame.midY - CGFloat(min(max(focus.y, 0), 1)) * height, frame.maxY - height), frame.minY)
        }
        var t = CGAffineTransform(scaleX: width, y: height)
            .concatenating(CGAffineTransform(translationX: x, y: y))
        if o.flipHorizontal {
            t = t.concatenating(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 2 * frame.midX, ty: 0))
        }
        if abs(rotation) > 0.01 {
            t = t.concatenating(CGAffineTransform(translationX: -frame.midX, y: -frame.midY))
                .concatenating(CGAffineTransform(rotationAngle: CGFloat(rotation) * .pi / 180))
                .concatenating(CGAffineTransform(translationX: frame.midX, y: frame.midY))
        }
        t = t.concatenating(CGAffineTransform(scaleX: 1 / canvasSize.width, y: 1 / canvasSize.height))
        return (t, Double(scale))
    }

    /// 画面の点 p に、time のとき素材の絵が映っているか(枠の余白は含めない)
    static func contains(_ p: NormalizedPoint, overlay: OverlayClip, time: Double, canvasSize: CGSize) -> Bool {
        guard overlay.contains(timelineTime: time),
              let placed = placement(overlay, at: time, canvasSize: canvasSize) else { return false }
        let q = CGPoint(x: CGFloat(p.x), y: CGFloat(p.y)).applying(placed.transform.inverted())
        guard q.x >= 0, q.x <= 1, q.y >= 0, q.y <= 1 else { return false }
        // 透けた所のある画像(枠の飾り・切り抜きなど)は、その所に絵が無ければ、見えているのは下の映像
        if overlay.isImage {
            var point = q
            if overlay.kenBurns.enabled, !overlay.parallax.enabled {
                let shown = overlay.duration > 0 ? min(max((time - overlay.start) / overlay.duration, 0), 1) : 0
                let crop = overlay.kenBurns.crop(at: shown).clamped()
                point = CGPoint(x: CGFloat(crop.x) + q.x * CGFloat(crop.width), y: CGFloat(crop.y) + q.y * CGFloat(crop.height))
            }
            if ImageClearness.isClear(overlay.url, at: point) { return false }
        }
        // 「枠いっぱい」は枠の外にはみ出した分を切り抜くので、枠の中かも見る(動き・回転があるときは絵の中かだけで決める)
        if overlay.fit == .fill, overlay.keyframes.isEmpty, abs(overlay.rotation) < 0.01 {
            let f = overlay.frame
            return p.x >= f.minX && p.x <= f.maxX && p.y >= f.minY && p.y <= f.maxY
        }
        return true
    }
}

/// 画像の透けた所。小さく縮めた絵で 1 度だけ調べて、覚えておく
enum ImageClearness {
    private final class Map {
        let width: Int
        let height: Int
        /// 上の行から順の、不透明さ(0 = 透けている)。空なら、透けた所の無い画像か、読めなかった画像
        let alpha: [UInt8]

        init(width: Int, height: Int, alpha: [UInt8]) {
            self.width = width
            self.height = height
            self.alpha = alpha
        }
    }

    private static let known = NSCache<NSURL, Map>()

    /// 画像の point(左上原点 0...1)に絵が無い(透けている)か
    static func isClear(_ url: URL, at point: CGPoint) -> Bool {
        let map: Map
        if let saved = known.object(forKey: url as NSURL) {
            map = saved
        } else {
            map = read(url) ?? Map(width: 0, height: 0, alpha: [])
            known.setObject(map, forKey: url as NSURL)
        }
        guard !map.alpha.isEmpty else { return false }
        let column = min(max(Int(point.x * CGFloat(map.width)), 0), map.width - 1)
        let row = min(max(Int(point.y * CGFloat(map.height)), 0), map.height - 1)
        return map.alpha[row * map.width + column] < 26
    }

    private static func read(_ url: URL) -> Map? {
        // 写真(JPEG)に透けた所は無い
        guard !["jpg", "jpeg"].contains(url.pathExtension.lowercased()),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 128
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return nil
        default: break
        }
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let isDrawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard isDrawn else { return nil }
        return Map(width: width, height: height, alpha: stride(from: 3, to: pixels.count, by: 4).map { pixels[$0] })
    }
}

extension EditorProject {
    /// 作品の比率・収め方を変えたあとに呼ぶ: モザイクを映像に合わせて置き直す(before は変える前の状態)
    func remapMosaics(from before: ProjectSnapshot) {
        let remapped = MosaicRemap.remapped(textClips, from: before, to: snapshot())
        if remapped != textClips {
            textClips = remapped
        }
    }
}
