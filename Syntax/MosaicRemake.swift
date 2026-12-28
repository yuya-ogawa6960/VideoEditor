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
        let route = FootageRoute(from: present, to: base)
        let own = MosaicRemap.remapped(base.textClips, from: original, to: base)
        var clips = own.flatMap { item -> [TextClip] in
            let parts = route.following(item)
            // 分けて出してある同じスタンプに、重ねて出さない
            return parts.count < 2 ? parts : parts.filter { part in
                !own.contains { $0.id != part.id && abs($0.start - part.start) < 0.05 && abs($0.end - part.end) < 0.05 && $0.looksSame(as: part) }
            }
        }
        TextClip.add(route.hidden(beside: clips), to: &clips)
        if let before = present.autoEditReport?.original.first {
            TextClip.add(FootageRoute(from: before, to: base).hidden(beside: clips, unlessIn: present), to: &clips)
        }
        clips = TextClip.separated(clips)
        if clips.map(\.start) != base.textClips.map(\.start) { clips.sort { $0.start < $1.start } }
        result.textClips = clips
        return result
    }
}

extension MosaicCarry {
    /// 作品 old で隠してあったのに、present にはもう映っていない所(切った場面)のモザイクとスタンプを、元の作品 original にも写したもの。
    /// その場面を戻したり、元の動画から作り直したりしても、隠した顔が映らないように
    static func remembering(_ old: ProjectSnapshot, in original: ProjectSnapshot, present: ProjectSnapshot) -> ProjectSnapshot {
        guard old.textClips.contains(where: { $0.isMosaic || $0.isSticker }) else { return original }
        let lost = FootageRoute(from: old, to: original).hidden(beside: original.textClips, unlessIn: present, completes: true)
        guard !lost.isEmpty else { return original }
        var result = original
        TextClip.add(lost, to: &result.textClips)
        result.textClips = TextClip.separated(result.textClips).sorted { $0.start < $1.start }
        return result
    }

    /// 隠したものを、新しく出る場面にも写した・のばしたとき、位置を確かめてもらう一言(していなければ nil)
    static func checkHint(before: [TextClip], after: [TextClip]) -> String? {
        if after.filter(\.isMosaic).count > before.filter(\.isMosaic).count {
            return String(localized: "モザイクの位置を確かめてください。")
        }
        func seconds(_ clips: [TextClip]) -> Double { clips.filter(\.isSticker).reduce(0) { $0 + $1.duration } }
        return seconds(after) > seconds(before) + 0.05 ? String(localized: "ステッカーの位置を確かめてください。") : nil
    }
}

extension EditorProject {
    /// 場面を切ったあとに呼ぶ(before: 切る前の作品)。切った所を隠していたモザイクとスタンプを、おまかせ編集の記録の「元の作品」にも
    /// 写しておく(前は、手で隠した場面を切ってから戻すと、隠した顔が映っていた)
    func rememberHidden(in before: ProjectSnapshot) {
        guard before.textClips.contains(where: { $0.isMosaic || $0.isSticker }),
              var report = autoEditReport, let original = report.original.first else { return }
        var present = snapshot()
        // 場面と一緒に消えたスタンプを、手で消したものと間違えない
        present.textClips = before.textClips
        let kept = MosaicCarry.remembering(before, in: original, present: present)
        guard kept.textClips != original.textClips else { return }
        report.original[0] = kept
        autoEditReport = report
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
    /// present: この作品に映っている絵の分は写さない(そちらの隠し方に合わせてあるとき)。
    /// スタンプを 2 か所以上に出すときは、どれも元の番号のまま(TextClip.separated で分ける)。
    /// completes: 同じスタンプが existing にもうあっても、足りない所の分は足す(切った場面の分を、少しずつ覚えていくとき)
    func hidden(beside existing: [TextClip], unlessIn present: ProjectSnapshot? = nil, completes: Bool = false) -> [TextClip] {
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
                result += stickers(for: item, now: present?.textClips.first { $0.id == item.id }, seen: seen,
                                   isKnown: !completes && known.contains(item.id), beside: existing + result, completes: completes)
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

        /// のばした所まで入れたもの
        var whole: TextClip { Self.held(item, from: from, to: to) }

        /// item を from〜to までのばしたもの(のばした間は、端の位置で止めておく)
        static func held(_ item: TextClip, from: Double, to: Double) -> TextClip {
            var out = item
            let lead = max(0, item.start - from)
            out.start -= lead
            out.duration = max(item.end, to) - out.start
            for i in out.keyframes.indices { out.keyframes[i].time += lead }
            return out
        }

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
            out = Self.held(out, from: start, to: to)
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
    /// joins: false なら、この 2 つはしない。onPicture: 絵の同じ点に付けるか(false なら、画面での位置は変えない)
    private func pieces(of item: TextClip, home: Clip, root: ClipPlacement, onPicture: Bool = true, joins: Bool = true) -> [Piece] {
        var result: [Piece] = []
        var hidesAll = true
        var last: Int?
        for (i, place) in places.enumerated() where source.clips.indices.contains(i) {
            let clip = source.clips[i]
            guard ClipOrigin.key(clip) == ClipOrigin.key(home),
                  clip.isStill || min(clip.endTime, home.endTime) - max(clip.startTime, home.startTime) > 0.005 else { continue }
            if item.start > place.start + 0.05 || item.end < place.end - 0.05 { hidesAll = false }
            guard item.end > place.start + 0.005, item.start < place.end - 0.005,
                  let made = piece(of: item, clip: clip, place: place, home: home, root: root, onPicture: onPicture) else { continue }
            result.append(made)
            if joins, last == i - 1, result.count > 1, result[result.count - 2].item.end <= made.item.start + 0.01 {
                Self.join(&result, at: result.count - 1)
            }
            last = i
        }
        guard joins, hidesAll, !result.isEmpty else { return result }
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

    private func piece(of item: TextClip, clip: Clip, place: ClipPlacement, home: Clip, root: ClipPlacement, onPicture: Bool) -> Piece? {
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
        let moved = !onPicture ? item.mosaicSlice(from: from, to: to, newStart: newStart, newEnd: newEnd, map: map)
            : placed(item, from: from, to: to, newStart: newStart, newEnd: newEnd, map: map) { time in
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

    /// 元からあるスタンプを、できあがりで動かした・出す時間や大きさを変えたときは、いまの出し方に替える(前の場所に戻って、隠した顔が見えていた)。
    /// いまは切ってあって映っていない所には、元のとおりに出す
    func following(_ item: TextClip) -> [TextClip] {
        guard item.isSticker, let now = source.textClips.first(where: { $0.id == item.id }), !places.isEmpty, !homes.isEmpty else { return [item] }
        let parts = stickerPieces(of: now)
        let seen = shown
        let whole = [(start: item.start, end: item.end)]
        /// いま映っている絵のうち、ranges に入る所
        func inSight(_ ranges: [(start: Double, end: Double)]) -> [(start: Double, end: Double)] {
            EditorProject.subtracting(EditorProject.subtracting(ranges, from: seen, minimumLength: 0.001), from: seen, minimumLength: 0.001)
        }
        let present = inSight(parts.map { (start: $0.item.start, end: $0.item.end) })
        let expected = inSight(whole)
        // 場面を切って短くなっただけなら、時間は変えていない
        let isRetimed = !EditorProject.subtracting(present, from: expected, minimumLength: 0.15).isEmpty
            || !EditorProject.subtracting(expected, from: present, minimumLength: 0.15).isEmpty
        let moves = !now.keyframes.isEmpty || !item.keyframes.isEmpty
        guard isRetimed || !now.looksSame(as: item) || (moves && !parts.allSatisfy { Self.movesAlike($0.item, item) }) else { return [item] }
        let rest = EditorProject.subtracting(seen, from: whole, minimumLength: 0.05).map { range in
            moves ? item.mosaicSlice(from: range.start, to: range.end, newStart: range.start, newEnd: range.end) { $0 }
                  : now.timed(from: range.start, to: range.end)
        }
        return TextClip.joined(parts.map { isRetimed ? $0.whole : $0.item } + rest)
    }

    /// base の同じ時刻に、同じ位置・大きさか(a が出ている間を見る)
    private static func movesAlike(_ a: TextClip, _ b: TextClip) -> Bool {
        func value(_ item: TextClip, _ time: Double) -> KeyframeInterpolator.Value {
            KeyframeInterpolator.value(at: time - item.start, keyframes: item.keyframes,
                                       fallback: .init(center: item.center, scale: item.scale, rotation: item.rotation, opacity: item.opacity))
        }
        return stride(from: max(a.start, b.start) + 0.05, to: min(a.end, b.end) - 0.05, by: 0.25).allSatisfy { time in
            let x = value(a, time), y = value(b, time)
            return abs(x.center.x - y.center.x) < 0.02 && abs(x.center.y - y.center.y) < 0.02
                && abs(x.scale - y.scale) < 0.05 && abs(x.rotation - y.rotation) < 3 && abs(x.opacity - y.opacity) < 0.05
        }
    }

    /// スタンプ item を、同じ絵が映る所に出したもの。others に同じものが出ている所には重ねない。
    /// now: いまの作品にある同じスタンプ。seen: いまの作品に映っている所。isKnown: 作り直す元の作品にもあるか
    private func stickers(for item: TextClip, now: TextClip?, seen: [(start: Double, end: Double)], isKnown: Bool,
                          beside others: [TextClip], completes: Bool) -> [TextClip] {
        var item = item
        var parts: [Piece]
        if let now {
            // いまもあるものは、いまは映っていない所の分だけ(見た目は、いまのもの)
            if now.keyframes.isEmpty, item.keyframes.isEmpty { item = now.timed(from: item.start, to: item.end) }
            parts = stickerPieces(of: item).flatMap { $0.outside(seen) }
        } else {
            parts = stickerPieces(of: item)
            // いま映っている所から消してあるものは、戻さない
            guard !isKnown, !parts.contains(where: { part in
                seen.contains { $0.start < part.item.end - 0.05 && $0.end > part.item.start + 0.05 }
            }) else { return [] }
        }
        let made = TextClip.joined(parts.map(\.whole))
        guard item.keyframes.isEmpty || completes else { return made }
        let same = others.filter { other in
            guard other.isSticker else { return false }
            if completes { return other.id == item.id || other.looksSame(as: item) }
            return other.keyframes.isEmpty && other.looksSame(as: item)
        }.map { (start: $0.start, end: $0.end) }
        return made.flatMap { one in
            EditorProject.subtracting(same, from: [(start: one.start, end: one.end)], minimumLength: 0.05).map { part in
                one.keyframes.isEmpty ? one.timed(from: part.start, to: part.end)
                    : one.mosaicSlice(from: part.start, to: part.end, newStart: part.start, newEnd: part.end) { $0 }
            }
        }
    }

    /// スタンプは画面に置いた飾りのことも多いので、位置は変えずに、出る時間だけを合わせる
    private func stickerPieces(of item: TextClip) -> [Piece] {
        let total = places.last?.end ?? 0
        let end = homes.last?.end ?? 0
        let joins = isAttached(item)
        let parts = zip(base.clips, homes).flatMap { pieces(of: item, home: $0, root: $1, onPicture: false, joins: joins) }
        guard item.start <= 0.05, item.end >= total - 0.05, end > 0.05 else { return parts }
        // 最初から最後まで出してあるもの(ロゴなど)は、作り直しても最初から最後まで
        var whole = item.timed(from: 0, to: end)
        whole.keyframes = parts.flatMap { part in
            part.item.keyframes.map { key in
                var moved = key
                moved.time += part.item.start
                return moved
            }
        }.sorted { $0.time < $1.time }
        return [Piece(item: whole, from: 0, to: end)]
    }

    /// 絵に付けたスタンプか(クリップの始まりから終わりまで出してあり、端も切れ目にそろえてある)。モザイクと同じに、切った間にも出す。
    /// 数秒の飾りが、短いクリップにたまたまかかっただけのときは false(切った間にも出すと、何分も出たままになっていた)
    private func isAttached(_ item: TextClip) -> Bool {
        let end = min(item.end, places.last?.end ?? 0)
        return places.contains { item.start <= $0.start + 0.05 && end >= $0.end - 0.05 }
            && places.contains { abs($0.start - item.start) < 0.05 || abs($0.end - end) < 0.05 }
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

// MARK: - 分けたスタンプ

extension TextClip {
    /// from〜to(作品の秒)に出したもの
    func timed(from: Double, to: Double) -> TextClip {
        var out = self
        out.start = from
        out.duration = max(0.001, to - from)
        return out
    }

    /// 見た目が同じか(番号・出る時間・動きは見ない)
    func looksSame(as other: TextClip) -> Bool {
        var a = timed(from: 0, to: 1)
        var b = other.timed(from: 0, to: 1)
        a.keyframes = []
        b.keyframes = []
        b.id = a.id
        return a == b
    }

    /// 1 つのスタンプを分けたもの parts を、続いている所でまとめる(動きを付けたものは分けたまま、重ならないようにする)。番号は変えない
    static func joined(_ parts: [TextClip]) -> [TextClip] {
        var result: [TextClip] = []
        for part in parts.sorted(by: { $0.start < $1.start }) {
            guard let last = result.last, part.start <= last.end + 0.05 else {
                result.append(part)
                continue
            }
            if last.keyframes.isEmpty, part.keyframes.isEmpty {
                result[result.count - 1].duration = max(last.end, part.end) - last.start
            } else if part.end > last.end + 0.05 {
                var next = part
                if part.start < last.end {
                    next = part.mosaicSlice(from: last.end, to: part.end, newStart: last.end, newEnd: part.end) { $0 }
                }
                // 続きなので、もう一度出てくる動きと音は付けない
                result[result.count - 1].animOut = .none
                next.animIn = .none
                next.sound = nil
                result.append(next)
            }
        }
        return result
    }

    /// new を足す。同じ見た目のスタンプに続く分は、そのスタンプをのばす
    static func add(_ new: [TextClip], to clips: inout [TextClip]) {
        for item in new {
            guard item.isSticker, item.keyframes.isEmpty, let i = clips.firstIndex(where: {
                $0.isSticker && $0.keyframes.isEmpty && $0.start <= item.end + 0.05 && $0.end >= item.start - 0.05 && $0.looksSame(as: item)
            }) else {
                clips.append(item)
                continue
            }
            clips[i] = clips[i].timed(from: min(clips[i].start, item.start), to: max(clips[i].end, item.end))
        }
    }

    /// 同じ番号のものが 2 つ以上あれば、いちばん長いもののほかに、新しい番号を付ける
    static func separated(_ clips: [TextClip]) -> [TextClip] {
        var longest: [UUID: Int] = [:]
        for (i, clip) in clips.enumerated() {
            if let j = longest[clip.id], clips[j].duration >= clip.duration { continue }
            longest[clip.id] = i
        }
        var result = clips
        for i in clips.indices where longest[clips[i].id] != i { result[i].id = UUID() }
        return result
    }
}
