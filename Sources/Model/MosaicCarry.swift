import Foundation

// =====================================================================
// 隠したもの(モザイク)を、映像と一緒に運ぶ。
//
// モザイクは映像とは別の部品で、時刻だけで位置を持つ。そのため映像を写す・止めた 1 コマを足す・
// 間に別の映像を入れると、写した先や後ろの映像にはモザイクが無く、隠した顔が映っていた。
// 映像を写す・足す所(見どころを先頭に入れる・終了画面・複製・フレーム保持・クリップの間への追加)は、
// どれもここを通して、同じ映像の同じ位置にモザイクを付ける。
// =====================================================================

enum MosaicCarry {
    /// 映像を写したときに一緒に写すもの。スタンプ(ステッカー)で顔を隠す人もいるので、
    /// アプリが自動で場面を選んで写すとき(見どころ・終了画面)はスタンプも写す
    private static func hides(_ item: TextClip, includingStickers: Bool) -> Bool {
        item.isMosaic || (includingStickers && item.isSticker)
    }

    /// snapshot の from〜to(作品の秒)に出ているモザイクの写し。同じ動きのまま、shift 秒だけずらした所に置く
    static func copies(in snapshot: ProjectSnapshot, from: Double, to: Double, shift: Double,
                       includingStickers: Bool = false) -> [TextClip] {
        guard to - from > 0.001 else { return [] }
        return snapshot.textClips.compactMap { item in
            guard hides(item, includingStickers: includingStickers) else { return nil }
            let a = max(item.start, from)
            let b = min(item.end, to)
            guard b - a > 0.001, !hidesOnlyOverlay(item, in: snapshot) else { return nil }
            var copy = item.mosaicSlice(from: a, to: b, newStart: a + shift, newEnd: b + shift) { $0 + shift }
            copy.id = UUID()
            return copy
        }
    }

    /// snapshot の time(作品の秒)に出ているモザイクを、その位置のまま動かさずに start から duration 秒置いたもの
    /// (その瞬間のコマを止めた静止画の上にかける)
    static func held(in snapshot: ProjectSnapshot, at time: Double, start: Double, duration: Double,
                     includingStickers: Bool = false) -> [TextClip] {
        guard duration > 0.001 else { return [] }
        // コマの丸めの分だけ、前後に余裕を見る
        let slack = 0.05
        return snapshot.textClips.compactMap { item in
            guard hides(item, includingStickers: includingStickers),
                  time >= item.start - slack, time <= item.end + slack,
                  !hidesOnlyOverlay(item, in: snapshot) else { return nil }
            var copy = item
            copy.id = UUID()
            copy.start = start
            copy.duration = duration
            // 続きなので、登場の動きは付けない(止めた頭で一瞬消えないように)
            copy.animIn = .none
            if !item.keyframes.isEmpty {
                let fallback = KeyframeInterpolator.Value(center: item.center, scale: item.scale,
                                                          rotation: item.rotation, opacity: item.opacity)
                let value = KeyframeInterpolator.value(at: time - item.start, keyframes: item.keyframes, fallback: fallback)
                copy.center = value.center
                copy.scale = value.scale
                copy.rotation = value.rotation
                copy.opacity = value.opacity
                copy.keyframes = []
            }
            return copy
        }
    }

    /// 重ねた素材(ワイプ・Bロール)の絵だけを隠しているモザイクか(出ている間ずっと、その素材の上にある)。
    /// 写すのは V1 の映像だけなので、重ねた素材に付けたモザイクは写さない
    static func hidesOnlyOverlay(_ item: TextClip, in snapshot: ProjectSnapshot) -> Bool {
        guard item.isMosaic, item.mosaic?.coversOverlays ?? false else { return false }
        return snapshot.overlays.contains { overlay in
            overlay.start <= item.start + 0.05 && overlay.end >= item.end - 0.05
                && [0.1, 0.5, 0.9].allSatisfy { part in
                    MosaicRemap.lies(item, on: overlay, at: item.start + item.duration * part, snapshot: snapshot)
                }
        }
    }

    /// 話を消さないつなぎ方(ClipTransition.keepsContent)では、切り替わりの前後に、クリップの外側の映像が少し見える。
    /// 切れ目で終わる(始まる)モザイクは、その分だけ描く時間をのばす(作品のデータは変えない。描くときだけ)。
    /// のばした間は、切れ目の位置で止めておく
    static func coveringTransitions(_ items: [TextClip], in snapshot: ProjectSnapshot,
                                    layout: [ClipPlacement]) -> [TextClip] {
        guard items.contains(where: { $0.isMosaic }) else { return items }
        var cuts: [(time: Double, handle: Double)] = []
        for i in snapshot.clips.indices.dropLast() where i < layout.count {
            let handle = CompositionBuilder.contentHandle(from: snapshot.clips[i], to: snapshot.clips[i + 1])
            if handle > 0.001 { cuts.append((time: layout[i].end, handle: handle)) }
        }
        guard !cuts.isEmpty else { return items }
        let near = 0.05
        return items.map { item in
            guard item.isMosaic else { return item }
            var out = item
            for cut in cuts {
                if out.start < cut.time - 0.001, out.end > cut.time - near, out.end < cut.time + cut.handle {
                    out.duration = cut.time + cut.handle - out.start
                }
                if out.end > cut.time + 0.001, out.start < cut.time + near, out.start > cut.time - cut.handle {
                    let lead = out.start - max(0, cut.time - cut.handle)
                    out.start -= lead
                    out.duration += lead
                    for k in out.keyframes.indices { out.keyframes[k].time += lead }
                }
            }
            return out
        }
    }
}

// MARK: - 止めた 1 コマの見え方

extension Clip {
    /// この静止画(clip の sourceTime のコマを止めたもの)を、そのコマと同じ見え方にする。
    /// 切り抜き・ズーム・回転・反転・画面分割の位置・マスク・画質補正・色・「背景を消す」を写し、キーフレーム・手ぶれ補正・
    /// 自動リフレームは止めた瞬間の値を固定の値として写す(写さないと構図が飛び、その上にかけたモザイクも顔から外れる。
    /// 「背景を消す」を写さないと、消したはずの部屋などが止めた画面に出てしまう)。
    /// usedAngleFrame: マルチカメラの別のカメラのコマを使った(手ぶれ補正・自動リフレームはメインのカメラで調べた値なので写さない)
    /// photoZoom: 写真のゆっくりしたズーム(イン / アウトのズーム)が、その瞬間に何倍だったか
    mutating func holdLook(of clip: Clip, at sourceTime: Double, usedAngleFrame: Bool, photoZoom: Double = 1) {
        geometry = clip.geometry
        mask = clip.mask
        enhance = clip.enhance
        filter = clip.filter
        backgroundRemoval = clip.backgroundRemoval
        if !clip.keyframes.isEmpty || abs(photoZoom - 1) > 0.0005 {
            let held = KeyframeInterpolator.value(at: sourceTime, keyframes: clip.keyframes,
                                                  fallback: ClipKeyframeTrack.identity)
            // 写真のズームは画面の中心まわりなので、位置のずれも同じだけ広がる
            let center = NormalizedPoint(x: 0.5 + (held.center.x - 0.5) * photoZoom,
                                         y: 0.5 + (held.center.y - 0.5) * photoZoom)
            keyframes = [Keyframe(time: 0, center: center, scale: held.scale * photoZoom,
                                  rotation: held.rotation, opacity: held.opacity)]
        }
        guard !usedAngleFrame else { return }
        // 同じ値を 2 つ並べて、動かない値として持たせる(コンポジタは静止画では 0 秒の値を使う)
        if clip.stabilization.isActive, let sample = clip.stabilization.sample(at: sourceTime) {
            var fixed = clip.stabilization
            fixed.samples = [StabilizationSample(time: 0, dx: sample.dx, dy: sample.dy, rotation: sample.rotation),
                             StabilizationSample(time: 1, dx: sample.dx, dy: sample.dy, rotation: sample.rotation)]
            stabilization = fixed
        }
        if clip.reframe.isActive {
            let center = clip.reframe.center(at: sourceTime)
            var fixed = clip.reframe
            fixed.samples = [ReframeSample(time: 0, center: center, confidence: 1),
                             ReframeSample(time: 1, center: center, confidence: 1)]
            reframe = fixed
        }
    }

    /// 写真のゆっくりしたズームが、クリップの終わりで何倍になっているか(VideoCompositor.stillZoom と同じ決まり)
    var photoZoomAtEnd: Double {
        guard isStill, !parallax.enabled else { return 1 }
        return animation.inType == .zoomIn || animation.outType == .zoomIn ? 1.1 : 1
    }
}

// MARK: - クリップの間に何かを入れるとき

extension EditorProject {
    /// 時刻 edge(前のクリップの終わり)をまたぐモザイクを 2 つに分ける。後ろ側は nextStart(次のクリップの頭)から始める。
    /// 分けた後ろ側は、後ろのクリップと一緒にずらせるようになる
    func splitMosaics(at edge: Double, nextStart: Double?) {
        let current = snapshot()
        var added: [TextClip] = []
        for i in textClips.indices {
            let item = textClips[i]
            guard item.isMosaic, item.start < edge - 0.001, item.end > edge + 0.001 else { continue }
            let from = max(item.start, min(nextStart ?? edge, edge))
            // 次のクリップの頭と同時に始まるものは、後ろのクリップのものとしてそのままずれる
            if item.start >= from - 0.0005 { continue }
            var tail = item.mosaicSlice(from: from, to: item.end, newStart: from, newEnd: item.end) { $0 }
            tail.id = UUID()
            added.append(tail)
            // 重ねた素材の上のモザイクは、素材と一緒に元の場所にも残す(素材はまたいだままずれないため)
            let onOverlay = (item.mosaic?.coversOverlays ?? false) && current.overlays.contains { overlay in
                overlay.start < edge && overlay.end > edge && MosaicRemap.lies(item, on: overlay, at: edge, snapshot: current)
            }
            if !onOverlay {
                textClips[i] = item.mosaicSlice(from: item.start, to: edge, newStart: item.start, newEnd: edge) { $0 }
            }
        }
        textClips.append(contentsOf: added)
    }
}
