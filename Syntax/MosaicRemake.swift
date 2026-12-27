import Foundation
import CoreGraphics

// =====================================================================
// おまかせ編集を、元の動画から作り直すとき(AI への直し・別の作り方・はじめから)。
// 作り直しは「おまかせ編集をかける前の作品」から始めるので、そのあとに手で付けたモザイクが無くなり、
// 隠した顔が映っていた(AI に見せる写真にも写っていた)。いまの隠し方を、同じ絵の同じ所に写しておく。
// =====================================================================

extension MosaicCarry {
    /// 元の作品 original から作り直す作品 base(画面の形は、いまの作品 present に合わせてある)を、いまと同じように隠す。
    ///   - 元からあるモザイクは、画面の形が変わっていたら、同じ絵の同じ所に置き直す
    ///   - あとから手で付けた・動かしたモザイクとスタンプは、同じ絵が映る所に足す(元からあるスタンプは、いまの見た目に替える)
    ///   - いまは切ってあって映っていない場面は、前の回を始めたときに隠していた所を隠す
    static func keepHidden(in base: ProjectSnapshot, original: ProjectSnapshot, present: ProjectSnapshot) -> ProjectSnapshot {
        var result = base
        result.textClips = MosaicRemap.remapped(base.textClips, from: original, to: base)
        let route = FootageRoute(from: present, to: result)
        result.textClips = result.textClips.map(route.following)
        result.textClips += route.hidden(beside: result.textClips)
        if let before = present.autoEditReport?.original.first {
            result.textClips += FootageRoute(from: before, to: result).hidden(beside: result.textClips, unlessIn: present)
        }
        if result.textClips.count != base.textClips.count { result.textClips.sort { $0.start < $1.start } }
        return result
    }
}

/// 作品 source に映っている絵が、作り直す元の作品 base のどこに映っているか
struct FootageRoute {
    private let source: ProjectSnapshot
    private let base: ProjectSnapshot
    private let places: [ClipPlacement]
    private let homes: [ClipPlacement]
    private let oldSize: CGSize
    private let newSize: CGSize

    /// 切った所の先にも、隠した顔が続いて映っていることが多い。先まで隠しておく長さ(秒)
    private let hold: Double

    init(from source: ProjectSnapshot, to base: ProjectSnapshot, hold: Double = 1) {
        self.source = source
        self.base = base
        self.hold = hold
        places = CompositionBuilder.timelineLayout(for: source)
        homes = CompositionBuilder.timelineLayout(for: base)
        oldSize = CompositionBuilder.renderSize(for: source, purpose: .preview)
        newSize = CompositionBuilder.renderSize(for: base, purpose: .preview)
    }

    /// source で隠しているものを、base の時刻と位置に合わせたもの。existing が同じ所をもう隠していれば足さない。
    /// present: この作品に映っている絵の分は写さない(そちらの隠し方に合わせてあるとき)
    func hidden(beside existing: [TextClip], unlessIn present: ProjectSnapshot? = nil) -> [TextClip] {
        // スタンプ(ステッカー)で顔を隠す人もいるので、スタンプも写す
        let items = source.textClips.filter { $0.isMosaic || $0.isSticker }
        guard !items.isEmpty, !source.clips.isEmpty, !base.clips.isEmpty else { return [] }
        let seen = present.map { FootageRoute(from: $0, to: base).shown } ?? []
        let seenOverlays = Set(present?.overlays.map(\.id) ?? [])
        let known = Set(existing.filter { !$0.isMosaic }.map(\.id))
        var covering = existing.filter { $0.isMosaic }
        var result: [TextClip] = []
        for item in items {
            guard item.isMosaic else {
                if !known.contains(item.id), let moved = spanning(item),
                   !seen.contains(where: { $0.start < moved.end - 0.05 && $0.end > moved.start + 0.05 }) { result.append(moved) }
                continue
            }
            let parts: [Piece]
            if let host = MosaicCarry.hostOverlay(of: item, in: source) {
                parts = seenOverlays.contains(host.id) ? [] : pieces(of: item, on: host)
            } else {
                parts = pieces(of: item).flatMap { $0.outside(seen) }
            }
            for part in parts {
                guard let missing = part.uncovered(by: covering) else { continue }
                covering.append(missing)
                result.append(missing)
            }
        }
        return result
    }

    /// source に映っている絵の、base での時刻
    private var shown: [(start: Double, end: Double)] {
        var result: [(start: Double, end: Double)] = []
        for clip in source.clips {
            for (home, root) in zip(base.clips, homes) where ClipOrigin.key(home) == ClipOrigin.key(clip) {
                if clip.isStill {
                    result.append((start: root.start, end: root.end))
                    continue
                }
                let lower = max(clip.startTime, home.startTime)
                let upper = min(clip.endTime, home.endTime)
                guard upper - lower > 0.005 else { continue }
                let there = home.shownOutputRange(from: lower, to: upper)
                result.append((start: root.start + there.start, end: root.start + there.end))
            }
        }
        return result
    }

    // MARK: 写したモザイク

    /// base に写したモザイク 1 つと、切れ目の先まで隠しておく範囲(base の秒)
    private struct Piece {
        var item: TextClip
        var from: Double
        var to: Double

        /// ranges に入っていない所だけ
        func outside(_ ranges: [(start: Double, end: Double)]) -> [Piece] {
            guard !ranges.isEmpty else { return [self] }
            return EditorProject.subtracting(ranges, from: [(start: item.start, end: item.end)], minimumLength: 0.05).map { part in
                let slice = item.mosaicSlice(from: part.start, to: part.end, newStart: part.start, newEnd: part.end) { $0 }
                return Piece(item: slice, from: slice.start, to: slice.end)
            }
        }

        /// まだ隠れていない所の分。全部隠れていれば nil
        func uncovered(by others: [TextClip]) -> TextClip? {
            let covered = others.filter { hidesAlike($0) }.map { MosaicCarry.matching(item, by: $0) }.max() ?? item.start
            guard item.end - covered > 0.05 else { return nil }
            var out = item
            var start = from
            if covered > item.start + 0.001 {
                out = item.mosaicSlice(from: covered, to: item.end, newStart: covered, newEnd: item.end) { $0 }
                start = covered
            }
            // のばした所は、端の位置で止めておく
            let lead = max(0, out.start - start)
            let end = max(out.end, to)
            out.start -= lead
            out.duration = end - out.start
            for i in out.keyframes.indices { out.keyframes[i].time += lead }
            out.id = UUID()
            return out
        }

        /// 同じ形・同じ強さか(強くした・四角に変えたモザイクは、前のものの上に重ねる)
        private func hidesAlike(_ other: TextClip) -> Bool {
            guard var a = item.mosaic, let b = other.mosaic else { return false }
            a.heightRatio = b.heightRatio
            return a == b
        }
    }

    /// 映像の上のモザイク。同じ絵が映る所の全部に付ける(同じ動画を 2 回使っていれば、2 か所)
    private func pieces(of item: TextClip) -> [Piece] {
        zip(base.clips, homes).flatMap { pieces(of: item, home: $0, root: $1) }
    }

    /// 元の動画 1 本の分。切った所が戻っても、隠した顔が映らないように、
    ///   - 切れ目をまたいで隠していたら、切った間も隠す(前半は前の位置、後半は次の位置)
    ///   - 映っている所を全部隠していたら、その動画はずっと隠す
    private func pieces(of item: TextClip, home: Clip, root: ClipPlacement) -> [Piece] {
        var result: [Piece] = []
        var hidesAll = true
        var last: Int?
        for (i, place) in places.enumerated() where source.clips.indices.contains(i) {
            let clip = source.clips[i]
            guard ClipOrigin.key(clip) == ClipOrigin.key(home),
                  clip.isStill || min(clip.endTime, home.endTime) - max(clip.startTime, home.startTime) > 0.005 else { continue }
            if item.start > place.start + 0.05 || item.end < place.end - 0.05 { hidesAll = false }
            guard item.end > place.start + 0.005, item.start < place.end - 0.005,
                  let made = piece(of: item, clip: clip, place: place, home: home, root: root) else { continue }
            result.append(made)
            if last == i - 1, result.count > 1, result[result.count - 2].item.end <= made.item.start + 0.01 {
                Self.join(&result, at: result.count - 1)
            }
            last = i
        }
        guard hidesAll, !result.isEmpty else { return result }
        result.sort { $0.item.start < $1.item.start }
        for i in result.indices.dropFirst() { Self.join(&result, at: i) }
        result[0].from = root.start
        result[result.count - 1].to = root.end
        return result
    }

    /// index とその前の間も隠す
    private static func join(_ pieces: inout [Piece], at index: Int) {
        let middle = (pieces[index - 1].item.end + pieces[index].item.start) / 2
        pieces[index - 1].to = max(pieces[index - 1].to, middle)
        pieces[index].from = min(pieces[index].from, middle)
    }

    private func piece(of item: TextClip, clip: Clip, place: ClipPlacement, home: Clip, root: ClipPlacement) -> Piece? {
        var from = max(item.start, place.start)
        var to = min(item.end, place.end)
        var newStart: Double
        var newEnd: Double
        let map: (Double) -> Double
        if clip.isStill {
            // 写真は、出ている間の同じ割合の所
            let ratio = root.duration / max(place.duration, 0.01)
            map = { root.start + ($0 - place.start) * ratio }
            newStart = map(from)
            newEnd = map(to)
        } else {
            // 動画は、元素材の同じ秒の所
            let a = clip.shownSourceTime(atOutputOffset: from - place.start)
            let b = clip.shownSourceTime(atOutputOffset: to - place.start)
            let lower = max(min(a, b), home.startTime)
            let upper = min(max(a, b), home.endTime)
            guard upper - lower > 0.005 else { return nil }
            let here = clip.shownOutputRange(from: lower, to: upper)
            from = max(from, place.start + here.start)
            to = min(to, place.start + here.end)
            let there = home.shownOutputRange(from: lower, to: upper)
            newStart = root.start + there.start
            newEnd = root.start + there.end
            map = { time in
                let source = min(max(clip.shownSourceTime(atOutputOffset: time - place.start), lower), upper)
                return root.start + home.shownOutputRange(from: source, to: source).start
            }
        }
        guard to - from > 0.002, newEnd - newStart > 0.002 else { return nil }
        let moved = placed(item, from: from, to: to, newStart: newStart, newEnd: newEnd, map: map) { time in
            let old = clip.sourceTime(atOutputOffset: max(0, time - place.start))
            let new = home.sourceTime(atOutputOffset: max(0, map(time) - root.start))
            return change(ClipCanvasMapping.transform(clip: clip, sourceTime: old, canvasSize: oldSize, scaling: source.canvas.scaling),
                          ClipCanvasMapping.transform(clip: home, sourceTime: new, canvasSize: newSize, scaling: base.canvas.scaling))
        }
        // 切れ目まで隠れているなら、その先も少し隠す(切った続きにも、同じ顔が映っている)
        let turned = !clip.isStill && clip.showsReversed != home.showsReversed
        let atHead = from <= place.start + 0.05
        let atTail = to >= place.end - 0.05
        if turned ? atTail : atHead { newStart = max(root.start, newStart - hold) }
        if turned ? atHead : atTail { newEnd = min(root.end, newEnd + hold) }
        return Piece(item: moved, from: newStart, to: newEnd)
    }

    /// 重ねた素材 old の絵に付いているモザイク。その素材が base にもあれば、同じ絵の同じ所に付ける
    private func pieces(of item: TextClip, on old: OverlayClip) -> [Piece] {
        guard let new = base.overlays.first(where: { $0.id == old.id }) ?? base.overlays.first(where: { $0.url == old.url }),
              old.duration > 0.01, new.duration > 0.01 else { return [] }
        // 写真は、出ている間の同じ割合の所。動画は、素材の同じ秒の所
        let slope = old.isImage ? new.duration / old.duration : old.speed / max(new.speed, 0.01)
        let origin = old.isImage ? new.start : new.start + (old.sourceStart - new.sourceStart) / max(new.speed, 0.01)
        guard slope.isFinite, slope > 0.0001, origin.isFinite else { return [] }
        let map: (Double) -> Double = { origin + ($0 - old.start) * slope }
        let from = max(item.start, old.start, old.start + (new.start - origin) / slope)
        let to = min(item.end, old.end, old.start + (new.end - origin) / slope)
        guard to - from > 0.005 else { return [] }
        let moved = placed(item, from: from, to: to, newStart: map(from), newEnd: map(to), map: map) { time in
            guard let a = OverlayCanvasMapping.placement(old, at: time, canvasSize: oldSize),
                  let b = OverlayCanvasMapping.placement(new, at: map(time), canvasSize: newSize) else { return .identity }
            return change(a.transform, b.transform)
        }
        // 素材が出ている間ずっと隠れているなら、長く出るようになっても、ずっと隠す
        return [Piece(item: moved,
                      from: item.start <= old.start + 0.05 ? min(new.start, moved.start) : moved.start,
                      to: item.end >= old.end - 0.05 ? max(new.end, moved.end) : moved.end)]
    }

    // MARK: スタンプ

    /// 元からあるスタンプを、できあがりで動かした・大きさを変えたときは、いまの見た目にする(前の場所に戻って、隠した顔が見えていた)
    func following(_ item: TextClip) -> TextClip {
        guard item.isSticker, let now = source.textClips.first(where: { $0.id == item.id }), Self.look(now) != Self.look(item),
              let moved = spanning(now) else { return item }
        // 場面を切って短くなっただけなら、元の長さで出す
        guard now.keyframes.isEmpty, item.keyframes.isEmpty, moved.start >= item.start - 0.1, moved.end <= item.end + 0.1 else { return moved }
        var out = now
        out.start = item.start
        out.duration = item.duration
        return out
    }

    /// 場所や大きさなどの見た目だけ(出る時刻と動きは、場面を切ると変わるので見ない)
    private static func look(_ item: TextClip) -> TextClip {
        var plain = item
        plain.start = 0
        plain.duration = 0
        plain.keyframes = []
        return plain
    }

    /// 画面に置いた飾りのことも多いので、位置は変えずに、出る時間だけを合わせる
    private func spanning(_ item: TextClip) -> TextClip? {
        let total = places.last?.end ?? 0
        let last = min(item.end, total)
        guard last - item.start > 0.05 else { return nil }
        var start = 0.0
        var end = homes.last?.end ?? 0
        if item.start > 0.05 || item.end < total - 0.05 {
            guard let a = home(of: item.start + 0.001) else { return nil }
            start = a
            // 切れ目でちょうど終わるときに、次のクリップの頭を見ない
            if let b = home(of: last - 0.002), b > a + 0.05 {
                end = b
            } else if let place = places.last(where: { $0.start <= item.start + 0.001 }),
                      let b = home(of: min(place.end, last) - 0.002), b > a + 0.05 {
                // 並びが変わっていて、終わりのほうが前に来るとき: 始まりのクリップの分だけ
                end = b
            } else {
                return nil
            }
        }
        var out = item
        out.start = start
        out.duration = end - start
        let keys: [Keyframe] = item.keyframes.compactMap { key in
            guard let moved = home(of: item.start + key.time) else { return nil }
            var copy = key
            copy.time = min(max(moved - start, 0), out.duration)
            return copy
        }
        if !keys.isEmpty { out.keyframes = keys.sorted { $0.time < $1.time } }
        return out
    }

    /// source の時刻 → 同じ絵が base に映っている時刻
    private func home(of time: Double) -> Double? {
        guard let i = places.indices.last(where: { time >= places[$0].start - 0.001 && time <= places[$0].end + 0.001 }) else { return nil }
        let clip = source.clips[i]
        let offset = min(max(time - places[i].start, 0), places[i].duration)
        let shown = clip.shownSourceTime(atOutputOffset: offset)
        let same = base.clips.indices.filter { index in
            let home = base.clips[index]
            guard ClipOrigin.key(home) == ClipOrigin.key(clip) else { return false }
            return home.isStill || (shown >= home.startTime - 0.05 && shown <= home.endTime + 0.05)
        }
        guard let j = same.first(where: { base.clips[$0].id == clip.id }) ?? same.first else { return nil }
        let home = base.clips[j]
        if home.isStill { return homes[j].start + offset / max(places[i].duration, 0.01) * homes[j].duration }
        let inside = min(max(shown, home.startTime), home.endTime)
        return homes[j].start + home.shownOutputRange(from: inside, to: inside).start
    }

    // MARK: 位置と大きさ

    /// 前の画面 → 新しい画面(絵の同じ点どうし)
    private func change(_ old: CGAffineTransform, _ new: CGAffineTransform) -> CGAffineTransform {
        guard abs(old.a * old.d - old.b * old.c) > 0.000_001 else { return .identity }
        return old.inverted().concatenating(new)
    }

    /// item の from〜to を、絵の同じ点に付けたまま、newStart〜newEnd に写したもの。
    /// map: source の時刻 → base の時刻。change: その時刻の、前の画面 → 新しい画面
    private func placed(_ item: TextClip, from: Double, to: Double, newStart: Double, newEnd: Double,
                        map: (Double) -> Double, change: (Double) -> CGAffineTransform) -> TextClip {
        var out = item
        out.start = newStart
        out.duration = max(0.001, newEnd - newStart)
        let base = change((from + to) / 2)
        // 見せ方が途中で動くとき(自動リフレームなど)は、細かく追いかける
        let isSteady = stride(from: from, through: to, by: 0.2).allSatisfy { time in
            let now = change(time)
            return [now.a - base.a, now.b - base.b, now.c - base.c, now.d - base.d, now.tx - base.tx, now.ty - base.ty]
                .allSatisfy { abs($0) < 0.002 }
        }
        // 90 度回したクリップでも足りるように、外側の四角で考える
        let width = item.widthRatio
        let height = item.mosaic?.heightRatio ?? 0.22
        out.widthRatio = Double(abs(base.a)) * width + Double(abs(base.c)) * height
        out.mosaic?.heightRatio = Double(abs(base.b)) * width + Double(abs(base.d)) * height
        let keys = item.keyframes.sorted { $0.time < $1.time }
        guard !keys.isEmpty || !isSteady else {
            out.center = point(item.center, base)
            return out
        }
        var times: [Double] = [from, to] + keys.map { item.start + $0.time }.filter { $0 > from + 0.001 && $0 < to - 0.001 }
        if !isSteady || keys.contains(where: { $0.easing != .linear }) {
            times += stride(from: from + 0.1, to: to - 0.05, by: 0.1)
        }
        let still = KeyframeInterpolator.Value(center: item.center, scale: item.scale, rotation: item.rotation, opacity: item.opacity)
        let size = area(base)
        let moved: [Keyframe] = times.map { time in
            let value = KeyframeInterpolator.valueFromSorted(at: time - item.start, keyframes: keys, fallback: still)
            let now = isSteady ? base : change(time)
            return Keyframe(time: min(max(map(time) - newStart, 0), out.duration), center: point(value.center, now),
                            scale: value.scale * (size > 0.0001 ? area(now) / size : 1), rotation: value.rotation,
                            opacity: value.opacity, easing: .linear)
        }
        out.keyframes = moved.sorted { $0.time < $1.time }
        return out
    }

    private func area(_ t: CGAffineTransform) -> Double { Double(abs(t.a * t.d - t.b * t.c)).squareRoot() }

    private func point(_ p: NormalizedPoint, _ t: CGAffineTransform) -> NormalizedPoint {
        let q = CGPoint(x: CGFloat(p.x), y: CGFloat(p.y)).applying(t)
        return NormalizedPoint(x: min(max(Double(q.x), -1), 2), y: min(max(Double(q.y), -1), 2))
    }
}
