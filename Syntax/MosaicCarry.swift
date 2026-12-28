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
        hostOverlay(of: item, in: snapshot) != nil
    }

    /// モザイクが絵を隠している、重ねた素材(無ければ nil)。いくつも重なっているときは、いちばん小さく映っているもの(ワイプ)。
    /// 画面いっぱいで下の映像も見える素材(半透明・背景を消した人物など)は数えない
    /// (下の映像の顔を隠しているのかもしれないので、映像に付いたモザイクとして扱う。
    /// 枠の飾りなど、透けた所のある画像は、モザイクの所が透けていれば OverlayCanvasMapping.contains が外す)
    static func hostOverlay(of item: TextClip, in snapshot: ProjectSnapshot) -> OverlayClip? {
        guard item.isMosaic, item.mosaic?.coversOverlays ?? false else { return nil }
        let hosts = snapshot.overlays.filter { overlay in
            guard overlay.start <= item.start + 0.05, overlay.end >= item.end - 0.05,
                  !overlay.mayShowFootageBelow else { return false }
            return [0.1, 0.5, 0.9].allSatisfy { part in
                MosaicRemap.lies(item, on: overlay, at: item.start + item.duration * part, snapshot: snapshot)
            }
        }
        return hosts.min { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }

    /// piece の頭から見て、いまのモザイク other が同じ所を隠しているのはいつまでか(頭から違えば piece の頭)
    static func matching(_ piece: TextClip, by other: TextClip) -> Double {
        guard other.start <= piece.start + 0.02 else { return piece.start }
        let unit = CGSize(width: 1, height: 1)
        let end = min(piece.end, other.end)
        for time in stride(from: piece.start, to: end, by: 0.1) {
            guard let a = piece.mosaicRect(at: time, in: unit), let b = other.mosaicRect(at: time, in: unit),
                  abs(a.minX - b.minX) < 0.01, abs(a.maxX - b.maxX) < 0.01,
                  abs(a.minY - b.minY) < 0.01, abs(a.maxY - b.maxY) < 0.01 else { return piece.start }
        }
        return max(piece.start, end)
    }

    /// 重ねた素材が old から new に動いた(切られた)とき、その絵を隠しているモザイクを、同じ絵の同じ所に付けたまま動かしたもの。
    /// 隠していた所が素材ごと切られたら空。素材の中の時刻が決められないとき(長さの変わった写真・動きを付けた素材)は nil
    static func following(_ item: TextClip, from old: OverlayClip, to new: OverlayClip) -> [TextClip]? {
        let removedHead = old.isImage ? 0 : (new.sourceStart - old.sourceStart) / max(old.speed, 0.01)
        let shift = new.start - old.start - removedHead
        if abs(new.duration - old.duration) < 0.001, abs(removedHead) < 0.001 {
            var moved = item
            moved.start += shift
            return [moved]
        }
        guard !old.isImage, old.keyframes.isEmpty else { return nil }
        let from = max(item.start, new.start - shift)
        let to = min(item.end, new.end - shift)
        guard to - from > 0.01 else { return [] }
        // 素材の終わりまで隠していて、素材が前より先まで映るようになったら、増えた分も隠す(動きは最後の所で止める)
        let reachesEnd = item.end >= old.end - 0.05 && new.end - shift > old.end
        return [item.mosaicSlice(from: from, to: to, newStart: from + shift,
                                 newEnd: reachesEnd ? new.end : to + shift) { $0 + shift }]
    }

    /// snapshot と、おまかせ編集をかける前の作品(覚えてあれば)。前の回に切った所に何を隠してあったかは、前の作品にしか残っていない
    static func states(of snapshot: ProjectSnapshot) -> [ProjectSnapshot] {
        [snapshot] + (snapshot.autoEditReport?.original ?? [])
    }

    /// clips のつなぎ目のうち、old には無かったもの(前のクリップの番号)
    static func newJoins(in clips: [Clip], old: [Clip]) -> [Int] {
        func mark(_ a: Clip, _ b: Clip) -> String {
            let end = a.showsReversed ? a.startTime : a.endTime
            let start = b.showsReversed ? b.endTime : b.startTime
            return "\(ClipOrigin.key(a))|\(end)|\(ClipOrigin.key(b))|\(start)"
        }
        let known = Set(zip(old, old.dropFirst()).map { mark($0, $1) })
        return clips.indices.dropLast().filter { !known.contains(mark(clips[$0], clips[$0 + 1])) }
    }

    /// 話を消さないつなぎ方では、切り替わりの前後に、クリップの外側(切った所)の映像が少し見える。
    /// known(前の作品)のどれかで、そこを隠していたモザイクやスタンプが、効果の間は出ないなら、その効果を外して、ふつうに切り替える
    /// (前は、切った所に映っていた顔が、一瞬だけ見えることがあった)。
    /// joins: 調べるつなぎ目(前のクリップの番号。nil なら全部)
    static func removeRevealingEffects(from clips: inout [Clip], known: [ProjectSnapshot], joins: [Int]? = nil) {
        for state in known { removeRevealingEffects(from: &clips, original: state, joins: joins) }
    }

    private static func removeRevealingEffects(from clips: inout [Clip], original: ProjectSnapshot, joins: [Int]?) {
        guard clips.contains(where: { $0.transition.isActive }) else { return }
        let items = original.textClips.filter { hides($0, includingStickers: true) && !hidesOnlyOverlay($0, in: original) }
        guard !items.isEmpty else { return }
        typealias Span = (start: Double, end: Double)
        let places = CompositionBuilder.timelineLayout(for: original)

        /// clip の端の外側(もう映像が無ければ nil)と内側が、元の作品で映っている時間
        func spans(_ clip: Clip, atEnd: Bool, handle: Double) -> (outside: Span?, inside: Span)? {
            guard let index = ClipOrigin.index(of: clip, in: original.clips), index < places.count else { return nil }
            let source = original.clips[index]
            let reach = handle * max(clip.speed, 0.01)
            // 逆再生では、元素材の手前の方が後に映る
            let isUpper = atEnd != clip.showsReversed
            let edge = isUpper ? clip.endTime : clip.startTime
            func shown(_ from: Double, _ to: Double) -> Span {
                let part = source.shownOutputRange(from: max(source.startTime, from), to: min(source.endTime, to))
                return (start: places[index].start + part.start, end: places[index].start + part.end)
            }
            let upper = shown(edge, edge + reach), lower = shown(edge - reach, edge)
            let outside = isUpper ? upper : lower
            return (outside: outside.end - outside.start > 0.001 ? outside : nil, inside: isUpper ? lower : upper)
        }
        func overlap(_ item: TextClip, _ span: Span) -> Double { min(item.end, span.end) - max(item.start, span.start) }
        func covers(_ item: TextClip, _ span: Span) -> Bool { item.start <= span.start + 0.02 && item.end >= span.end - 0.02 }

        for i in joins ?? Array(clips.indices) where clips.indices.contains(i) && clips.indices.contains(i + 1) {
            let handle = CompositionBuilder.contentHandle(from: clips[i], to: clips[i + 1])
            guard handle > 0.001 else { continue }
            let sides = [spans(clips[i], atEnd: true, handle: handle), spans(clips[i + 1], atEnd: false, handle: handle)]
            let reveals = sides.indices.contains { k in
                guard let side = sides[k], let outside = side.outside else { return false }
                return items.contains { item in
                    guard overlap(item, outside) > 0.001 else { return false }
                    let reachesCut = covers(item, side.inside) || overlap(item, side.inside) > 0.06
                    // 切れ目まで続くモザイクは、下の coveringTransitions で、効果の間も隠れる
                    if item.isMosaic { return !reachesCut }
                    // スタンプはのばさないので、切り替わった先の場面にも出ているときだけ
                    guard reachesCut, let other = sides[1 - k] else { return true }
                    return !covers(item, other.inside)
                }
            }
            if reveals { clips[i].transition = ClipTransition() }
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

private extension OverlayClip {
    /// 画面いっぱいに重ねていて、下の映像も見えるかもしれないか(半透明・合成・背景を消した・形で抜いた)
    var mayShowFootageBelow: Bool {
        guard frame.width >= 0.9, frame.height >= 0.9 else { return false }
        return opacity < 0.99 || blendMode != nil || backgroundRemoval.isActive || mask.isActive
            || keyframes.contains { $0.opacity < 0.99 }
    }
}

// MARK: - 重ねた素材の上のモザイク

extension EditorProject {
    /// 重ねた素材の絵を隠しているモザイクと、その素材。部品を動かす前に取っておき、動かしたあとで followOverlays に渡す。
    /// clips: 部品がまだ付いている、前のクリップの並び(クリップだけ先に変わっているとき)
    func mosaicsOnOverlays(clips old: [Clip]? = nil) -> [(item: TextClip, overlay: OverlayClip)] {
        guard !overlays.isEmpty, textClips.contains(where: { $0.isMosaic }) else { return [] }
        var current = snapshot()
        if let old { current.clips = old }
        var result: [(item: TextClip, overlay: OverlayClip)] = []
        for item in textClips {
            if let overlay = MosaicCarry.hostOverlay(of: item, in: current) {
                result.append((item: item, overlay: overlay))
            }
        }
        return result
    }

    /// 重ねた素材の上のモザイクを、素材が動いたとおりに動かす。
    /// 前は下の映像の切れ目だけを見て動かしていたので、素材と離ればなれになって、素材に映った顔が見えることがあった
    func followOverlays(_ carried: [(item: TextClip, overlay: OverlayClip)]) {
        guard !carried.isEmpty else { return }
        var items = textClips
        for (item, old) in carried {
            guard let new = overlays.first(where: { $0.id == old.id }),
                  let moved = MosaicCarry.following(item, from: old, to: new) else { continue }
            let place = items.firstIndex(where: { $0.id == item.id }) ?? items.count
            items.removeAll { $0.id == item.id }
            items.insert(contentsOf: moved, at: min(place, items.count))
        }
        textClips = items
        sortTextClips()
    }

    /// 重ねた動画 id の、from から先に映っている絵を、元の作品(before)と同じように隠す
    /// (カットした場面を戻すと、切れ目をまたぐ動画が伸びて、隠していない続きが映るため)。
    /// いまのモザイクが同じ所を隠している間は、足さない
    func coverOverlay(_ id: UUID, from: Double, as before: ProjectSnapshot) {
        guard let now = overlays.first(where: { $0.id == id }), let old = before.overlays.first(where: { $0.id == id }),
              now.end - from > 0.01 else { return }
        var rest = now
        rest.start = from
        rest.duration = now.end - from
        rest.sourceStart = now.sourceStart + (from - now.start) * now.speed
        // 編集のあとで作品の比率を変えていたら、いまの画面に合わせた位置で足す
        let placed = MosaicRemap.remapped(before.textClips, from: before, to: snapshot())
        var added: [TextClip] = []
        for (item, fitted) in zip(before.textClips, placed) where MosaicCarry.hostOverlay(of: item, in: before)?.id == id {
            for piece in MosaicCarry.following(fitted, from: old, to: rest) ?? [] {
                let covered = textClips.filter { $0.id == item.id }.map { MosaicCarry.matching(piece, by: $0) }.max() ?? piece.start
                guard piece.end - covered > 0.01 else { continue }
                var missing = piece.mosaicSlice(from: covered, to: piece.end, newStart: covered, newEnd: piece.end) { $0 }
                missing.id = UUID()
                added.append(missing)
            }
        }
        textClips.append(contentsOf: added)
    }
}

// MARK: - クリップの間に何かを入れるとき

extension EditorProject {
    /// 時刻 edge(前のクリップの終わり)をまたぐモザイクを 2 つに分ける。後ろ側は nextStart(次のクリップの頭)から始める。
    /// 分けた後ろ側は、後ろのクリップと一緒にずらせるようになる。
    /// whole: 分けないもの(重ねた素材と一緒に動かすモザイク)
    func splitMosaics(at edge: Double, nextStart: Double?, except whole: Set<UUID> = []) {
        let current = snapshot()
        var added: [TextClip] = []
        for i in textClips.indices {
            let item = textClips[i]
            guard item.isMosaic, !whole.contains(item.id), item.start < edge - 0.001, item.end > edge + 0.001 else { continue }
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
