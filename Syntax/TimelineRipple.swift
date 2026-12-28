import Foundation

// =====================================================================
// クリップ削除に合わせて、タイムライン上の部品(字幕・章タイトル・テロップ・テキスト・
// 手書き・マーカー・重ね合わせ・ナレーション・一部だけに流す BGM の範囲)を消したり前に詰めたりする。
//
// これらの部品は「出力タイムライン上の秒」だけで位置を持ち、どのクリップに属するかを
// 覚えていない。そのためクリップを消しても同じ時刻に残り、後から追加した別の動画の上に
// 前の字幕が出てしまっていた。
// トリム・並べ替えなど配置の変更に合わせて付いて動かす処理(ClipLayoutSnapshot)もここ。
// =====================================================================

extension EditorProject {

    /// 動かしたあとの部品を残すか。短くなりすぎた切れ端は消すが、もともと短いもの(「チッ」「ぱちん」などの効果音)は、
    /// 自分が切られていなければ残す(前は、離れた所のクリップを 1 つ消しただけで、作品中の短い効果音が全部消えていた)
    static func keepsItem(_ length: Double, original: Double, minimum: Double = 0.2) -> Bool {
        length > 0.001 && length >= min(minimum, original - 0.001)
    }

    /// 出力タイムライン上の [from, to) を取り除いて後ろを詰めたときの時刻の対応
    private struct RippleMap {
        let from: Double
        let to: Double
        var gap: Double { max(0, to - from) }

        /// 取り除いた区間の中の時刻は from に寄せる
        func map(_ t: Double) -> Double {
            if t < from { return t }
            if t >= to { return t - gap }
            return from
        }

        /// 時刻が取り除いた区間の中にあるか
        func isInside(_ t: Double) -> Bool { t >= from && t < to }

        /// 取り除く区間をまたぐ部品(itemStart から始まる)のキーフレーム。区間より前のキーはそのまま、
        /// 区間の中のキーは消し、後ろのキーは区間の長さだけ前へ詰める(切れ目には区間の終わりの補間値のキーを入れる)
        func keyframes(_ keyframes: [Keyframe], spanningFrom itemStart: Double) -> [Keyframe] {
            guard !keyframes.isEmpty else { return keyframes }
            let cut = from - itemStart
            var head = keyframes.filter { $0.time < cut }
            if !head.isEmpty {
                // 切れ目の直前まで元の動きを保つ(値が変わるのは切れ目だけ。動画のカットと同じ)。
                // 入れないと、最後のキーから切れ目の後ろの値へ少しずつ動き、追尾のモザイクが顔から外れる
                let v = KeyframeInterpolator.value(at: cut, keyframes: keyframes,
                                                   fallback: KeyframeInterpolator.Value(center: .center, scale: 1, rotation: 0, opacity: 1))
                head.append(Keyframe(time: max(0, cut - 0.001), center: v.center, scale: v.scale,
                                     rotation: v.rotation, opacity: v.opacity))
            }
            let tail = KeyframeInterpolator.shifted(keyframes, removingHead: to - itemStart).map { key -> Keyframe in
                var k = key
                k.time += cut
                return k
            }
            return head + tail
        }
    }

    /// 出力タイムラインの [from, to) を取り除く。区間の中の部品は消し、
    /// またがる部品は切り詰め、後ろの部品は前に詰める。
    /// keepingSubtitlesAndMarkers: 字幕とマーカーは呼ぶ側で動かす(removeOutputRanges。字幕は 0.1 秒まで残し、マーカーは消さずに寄せる)
    func removeTimelineRange(from: Double, to: Double, keepingSubtitlesAndMarkers: Bool = false) {
        let ripple = RippleMap(from: from, to: to)
        guard ripple.gap > 0.001 else { return }
        // BGM の拍のマーカーは曲に付いたままにするので、BGM を流し始める位置が動いた分だけ最後に動かす
        let bgmStartBefore = audio.bgmStart
        // 重ねた素材(ワイプ・Bロール)の上のモザイクは、最後に素材と一緒に動かす(素材の中身は、区間の中でも続いているため)
        let onOverlays = mosaicsOnOverlays()

        // 字幕
        if !keepingSubtitlesAndMarkers {
            subtitles = subtitles.compactMap { cue in
                let start = ripple.map(cue.start)
                let end = ripple.map(cue.end)
                guard Self.keepsItem(end - start, original: cue.end - cue.start) else { return nil }
                var result = cue
                result.start = start
                result.end = end
                result.words = cue.words.compactMap { word in
                    let ws = ripple.map(word.start)
                    let we = ripple.map(word.end)
                    guard we > ws else { return nil }
                    var w = word
                    w.start = ws
                    w.end = we
                    return w
                }
                return CutCaption.apply(cue, mapped: result, map: ripple.map)
            }
        }

        // 章タイトル
        titleCards = titleCards.compactMap { card in
            let start = ripple.map(card.start)
            let end = ripple.map(card.start + card.duration)
            guard Self.keepsItem(end - start, original: card.duration) else { return nil }
            var result = card
            result.start = start
            result.duration = end - start
            return result
        }

        // ネームプレート・場所テロップ
        lowerThirds = lowerThirds.compactMap { item in
            let start = ripple.map(item.start)
            let end = ripple.map(item.start + item.duration)
            guard Self.keepsItem(end - start, original: item.duration) else { return nil }
            var result = item
            result.start = start
            result.duration = end - start
            return result
        }

        // テキスト・ステッカー
        textClips = textClips.compactMap { item in
            let start = ripple.map(item.start)
            let end = ripple.map(item.start + item.duration)
            // モザイクは短い切れ端も残す(消すと、その一瞬だけ顔が映る)
            guard Self.keepsItem(end - start, original: item.duration, minimum: item.isMosaic ? 0.01 : 0.2) else { return nil }
            var result = item
            result.start = start
            result.duration = end - start
            if ripple.isInside(item.start) {
                // 先頭が切られたぶん、キーフレームを前にずらす
                result.keyframes = KeyframeInterpolator.shifted(item.keyframes, removingHead: to - item.start)
            } else if item.start < from, item.start + item.duration > to {
                // 区間をまたぐ(追尾のモザイクなど): 区間より後ろのキーを前に詰める。
                // 詰めないと無音カット・削除のあと、モザイクが顔から遅れていた
                result.keyframes = ripple.keyframes(item.keyframes, spanningFrom: item.start)
            }
            return result
        }

        // 手書き
        drawings = drawings.compactMap { item in
            let start = ripple.map(item.start)
            let end = ripple.map(item.start + item.duration)
            guard Self.keepsItem(end - start, original: item.duration) else { return nil }
            var result = item
            result.start = start
            result.duration = end - start
            return result
        }

        // 映像エフェクト
        videoEffects = videoEffects.compactMap { item in
            let start = ripple.map(item.start)
            let end = ripple.map(item.start + item.duration)
            guard Self.keepsItem(end - start, original: item.duration) else { return nil }
            var result = item
            result.start = start
            result.duration = end - start
            return result
        }

        // マーカー(区間の中にあったものは消す)
        if !keepingSubtitlesAndMarkers {
            markers = markers.compactMap { marker in
                // BGM の拍は映像を詰めても曲の同じ所にある(前は映像と一緒に動き、1 回詰めるだけで曲からずれていた)
                if marker.fromBGM { return marker }
                guard !ripple.isInside(marker.time) else { return nil }
                var result = marker
                result.time = ripple.map(marker.time)
                return result
            }
        }

        // 重ね合わせ(Bロール・ワイプ・写真)
        overlays = overlays.compactMap { item in
            let start = ripple.map(item.start)
            let end = ripple.map(item.start + item.duration)
            guard Self.keepsItem(end - start, original: item.duration) else { return nil }
            var result = item
            if ripple.isInside(item.start) {
                let removedHead = to - item.start
                if !item.isImage {
                    result.sourceStart = item.sourceStart + removedHead * item.speed
                }
                result.keyframes = KeyframeInterpolator.shifted(item.keyframes, removingHead: removedHead)
            } else if item.isImage, item.start < from, item.start + item.duration > to {
                // 区間をまたぐ写真・ロゴの動きは、テキストと同じく下の映像と一緒に詰める(重ねた動画は中身が続いているので、そのまま)
                result.keyframes = ripple.keyframes(item.keyframes, spanningFrom: item.start)
            }
            result.start = start
            result.duration = end - start
            return result
        }

        // ナレーション。リンク解除した音声(track あり)は映像の音そのものなので、区間をまたぐときは
        // 映像と同じ所で 2 つに分けて区間の中を飛ばす(縮めるだけだと、区間の中の声が鳴り続けて後ろの口の動きとずれ、
        // J・L カットの両方のはみ出しが残ったときは、後ろのはみ出しの代わりに消したクリップの冒頭の声が鳴っていた)
        var movedNarration: [NarrationClip] = []
        var didSplitNarration = false
        for item in narration {
            if item.track != nil, item.start < from, item.end > to {
                var head = item
                head.duration = from - item.start
                head.fadeIn = min(item.fadeIn, head.duration)
                head.fadeOut = 0
                var tail = item
                tail.id = UUID()
                tail.start = from
                tail.sourceStart = item.sourceStart + (to - item.start)
                tail.duration = item.end - to
                tail.fadeIn = 0
                tail.fadeOut = min(item.fadeOut, tail.duration)
                // 映像の切れ端(0.05 秒より長いものは残る)と同じだけ残す
                if head.duration > 0.05 { movedNarration.append(head) }
                if tail.duration > 0.05 { movedNarration.append(tail) }
                didSplitNarration = true
                continue
            }
            let start = ripple.map(item.start)
            let end = ripple.map(item.start + item.duration)
            guard Self.keepsItem(end - start, original: item.duration) else { continue }
            var result = item
            // 追加した曲は、頭が消えた区間に入っていても曲の頭から鳴らす(BGM と同じ。声は映像に合わせて頭を飛ばす)
            if ripple.isInside(item.start), !item.isMusic {
                result.sourceStart = item.sourceStart + (to - item.start)
            }
            result.start = start
            result.duration = end - start
            movedNarration.append(result)
        }
        narration = movedNarration
        if didSplitNarration { sortNarration() }

        // 一部だけに流している BGM の範囲も同じように詰める(範囲がまるごと消えたら、ほかの部品と同じく BGM も外す)
        if audio.bgmURL != nil, audio.bgmIsPartial {
            let start = ripple.map(audio.bgmStart)
            if let end = audio.bgmEnd {
                let newEnd = ripple.map(end)
                if newEnd - start < AudioSettings.bgmMinimumLength {
                    removeBGMForEmptyRange()
                } else {
                    audio.bgmStart = start
                    audio.bgmEnd = newEnd
                }
            } else {
                audio.bgmStart = start
            }
        }
        moveBGMBeatMarkers(fromBGMStart: bgmStartBefore)
        followOverlays(onOverlays)
    }

    /// 流す範囲が無くなった BGM を外す(その曲の拍のマーカーも一緒に消す)
    private func removeBGMForEmptyRange() {
        audio.bgmURL = nil
        audio.bgmName = nil
        audio.bgmSourceStart = 0
        markers.removeAll { $0.fromBGM }
    }

    /// BGM の拍のマーカー(TimelineMarker.fromBGM)を、BGM を流し始める位置が動いた分だけ動かす。
    /// 最初から流す BGM は 0 秒に付いたままなので動かない。一部だけに流す BGM は、範囲の頭が動いた分だけ一緒に動く
    /// (曲は範囲の頭から鳴るため)。oldStart = 動かす前の audio.bgmStart
    func moveBGMBeatMarkers(fromBGMStart oldStart: Double) {
        guard audio.bgmURL != nil else { return }
        let delta = audio.bgmStart - oldStart
        guard abs(delta) > 0.000001 else { return }
        for i in markers.indices where markers[i].fromBGM {
            markers[i].time = max(0, markers[i].time + delta)
        }
    }

    /// 「最後まで」流す BGM の始まりが、動画の終わり(か、そのすぐ手前)まで来ていたら外す。
    /// クリップを消した・縮めた・並べ替えたあとに呼ぶ(前は鳴らない BGM がタイムラインの端に細く残り、
    /// あとでクリップを足すと、そこから鳴り出していた)。
    /// removeTimelineRange の中では呼ばない(無音カットは区間ごとに何回も詰めるので、途中の長さと比べてしまう)
    func removeBGMIfStartsPastEnd() {
        guard audio.bgmURL != nil, audio.bgmIsPartial, audio.bgmEnd == nil else { return }
        if audio.bgmStart > layoutDuration - AudioSettings.bgmMinimumLength {
            removeBGMForEmptyRange()
        }
    }

    /// クリップを削除したときに一緒に消える(または切られる)、リンク解除した音声の数。
    /// 削除のお知らせに「分けた音声も消えた」ことを書くのに使う(削除する前に呼ぶ)
    func detachedAudioCount(overlappingClip id: UUID) -> Int {
        guard let range = outputRange(ofClip: id) else { return 0 }
        return narration.filter { item in
            item.track != nil && min(item.end, range.end) - max(item.start, range.start) >= 0.2
        }.count
    }

    // MARK: - ナレーション・効果音が鳴っている所(無音カット・話の整理で詰めない)

    /// ナレーション・効果音・リンク解除した音声が鳴っている所(出力タイムラインの秒。前後に pad を足してまとめたもの)。
    /// 音量 0 のものは数えない
    static func narrationBusyRanges(_ items: [NarrationClip], pad: Double = 0.1) -> [(start: Double, end: Double)] {
        // 追加した曲(2 曲目以降の BGM)は数えない(BGM と同じ。数えると、曲が鳴っている間の無音がどこも詰められなくなる)
        let raw = items.filter { $0.duration > 0.01 && $0.volume > 0.001 && !$0.isMusic }
            .map { (start: max(0, $0.start - pad), end: $0.end + pad) }
            .sorted { $0.start < $1.start }
        var merged: [(start: Double, end: Double)] = []
        for r in raw {
            if let last = merged.last, r.start <= last.end {
                merged[merged.count - 1].end = max(last.end, r.end)
            } else {
                merged.append(r)
            }
        }
        return merged
    }

    /// ranges(出力タイムラインの秒)から busy の所を除いた残り。minimumLength より短い切れ端は捨てる
    static func subtracting(_ busy: [(start: Double, end: Double)], from ranges: [(start: Double, end: Double)],
                            minimumLength: Double) -> [(start: Double, end: Double)] {
        guard !busy.isEmpty else { return ranges }
        var result: [(start: Double, end: Double)] = []
        for range in ranges {
            var pieces: [(start: Double, end: Double)] = [range]
            for b in busy where b.end > range.start && b.start < range.end {
                var next: [(start: Double, end: Double)] = []
                for p in pieces {
                    if b.end <= p.start || b.start >= p.end {
                        next.append(p)
                        continue
                    }
                    if b.start > p.start { next.append((start: p.start, end: b.start)) }
                    if b.end < p.end { next.append((start: b.end, end: p.end)) }
                }
                pieces = next
            }
            result.append(contentsOf: pieces.filter { $0.end - $0.start >= minimumLength })
        }
        return result
    }

    /// 無音カット用: このクリップ(出力タイムラインの placementStart から)の上でナレーション・効果音などが鳴っている所を、
    /// 元素材の秒の範囲で返す(「残す範囲」に足すと、その所は詰めない。詰めるとナレーションの終わりが切れ、話の間の効果音が消えていた)
    func narrationSourceRanges(in clip: Clip, placementStart: Double) -> [(start: Double, end: Double)] {
        let clipEnd = placementStart + clip.outputDuration
        var result: [(start: Double, end: Double)] = []
        for busy in Self.narrationBusyRanges(narration) where busy.end > placementStart && busy.start < clipEnd {
            let a = clip.sourceTime(atOutputOffset: max(0, busy.start - placementStart))
            let b = clip.sourceTime(atOutputOffset: min(clipEnd, busy.end) - placementStart)
            if b > a { result.append((start: a, end: b)) }
        }
        return result
    }

    /// 出力タイムラインの time に length 秒を差し込んだ(クリップを途中に追加した)とき、
    /// time 以降に始まる部品を同じだけ後ろへずらす(元の動画と同じ場所に付いたままにする)。
    /// time をまたいでいる部品(前から続いている BGM など)は途切れさせないよう、そのままにする。
    /// overlapStart: 差し込んだ所の後ろのクリップの頭(トランジションで前のクリップと重なっているとき)。
    /// 重なりの中から始まり前のクリップの終わり(time)より後ろまで続く部品は、後ろのクリップのものとして一緒にずらす
    /// (クリップを複製したとき、後ろのクリップの冒頭の字幕などが複製したクリップの上に残っていた)
    /// splitsMosaics: 差し込んだ所をまたぐモザイクを 2 つに分け、後ろの半分を後ろの映像と一緒にずらす
    /// (前は分けずに残していたので、後ろの映像の隠した所が、差し込んだ長さだけ見えていた)。
    /// 呼ぶ側で先に分けてあるときは false
    func insertTimelineGap(at time: Double, length: Double, overlapStart: Double? = nil, splitsMosaics: Bool = true) {
        guard length > 0.001 else { return }
        // 重ねた素材の上のモザイクは分けずに、最後に素材と一緒に動かす(素材がその場に残るなら、モザイクも残る)
        let onOverlays = splitsMosaics ? mosaicsOnOverlays() : []
        if splitsMosaics {
            // 前のクリップの終わり。overlapStart があるときの time はその終わり。無いときの time は次のクリップの頭なので、
            // 重なりがあれば前のクリップはもう少し後ろまで映っている(差し込んでも、前のクリップの位置は変わらない)
            let previousEnd = overlapStart == nil
                ? CompositionBuilder.timelineLayout(for: snapshot()).last(where: { $0.start < time - 0.001 })?.end ?? time
                : time
            splitMosaics(at: max(time, previousEnd), nextStart: overlapStart ?? time,
                         except: Set(onOverlays.map { $0.item.id }))
        }
        let edge = time - 0.001
        let bgmStartBefore = audio.bgmStart
        // クリップはもう入っているので、差し込む前の長さは length を引いて求める
        extendChapterLabels(forInsertionAt: time, length: length, oldVideoEnd: layoutDuration - length)
        func follows(_ start: Double, _ end: Double) -> Bool {
            if start >= edge { return true }
            guard let overlapStart else { return false }
            return start >= overlapStart - 0.0005 && end > time + 0.0005
        }

        subtitles = subtitles.map { cue in
            guard follows(cue.start, cue.end) else { return cue }
            var result = cue
            result.start += length
            result.end += length
            result.words = cue.words.map { word in
                var w = word
                w.start += length
                w.end += length
                return w
            }
            // 映像と一緒にずれただけなので、言葉の時刻は合ったまま
            result.cutTimed = cue.cutTimed
            return result
        }
        titleCards = titleCards.map { item in
            guard follows(item.start, item.start + item.duration) else { return item }
            var result = item
            result.start += length
            return result
        }
        lowerThirds = lowerThirds.map { item in
            guard follows(item.start, item.start + item.duration) else { return item }
            var result = item
            result.start += length
            return result
        }
        // キーフレームは部品の先頭からの秒なので、start だけずらせばよい
        textClips = textClips.map { item in
            guard follows(item.start, item.start + item.duration)
                    || chapterLabelFollowsMarker(item, threshold: edge) else { return item }
            var result = item
            result.start += length
            return result
        }
        drawings = drawings.map { item in
            guard follows(item.start, item.start + item.duration) else { return item }
            var result = item
            result.start += length
            return result
        }
        videoEffects = videoEffects.map { item in
            guard follows(item.start, item.start + item.duration) else { return item }
            var result = item
            result.start += length
            return result
        }
        markers = markers.map { marker in
            // BGM の拍は曲に付いたまま(下で BGM の範囲と一緒に動かす)
            guard marker.time >= edge, !marker.fromBGM else { return marker }
            var result = marker
            result.time += length
            return result
        }
        overlays = overlays.map { item in
            guard follows(item.start, item.start + item.duration) else { return item }
            var result = item
            result.start += length
            return result
        }
        narration = narration.map { item in
            guard follows(item.start, item.start + item.duration) else { return item }
            var result = item
            result.start += length
            return result
        }
        // 一部だけに流している BGM: 差し込んだ所より後ろの端だけずらす(範囲がまたいでいるときは途切れさせずに延ばす)
        if audio.bgmURL != nil, audio.bgmIsPartial {
            // 終わりがちょうど差し込んだ所(クリップの切れ目に合わせた終わり)なら延ばさない
            // (前は edge = time - 0.001 と比べていたので、切れ目で終わる BGM が差し込んだクリップの上まで伸びていた)
            if let end = audio.bgmEnd, end > time + 0.001 {
                audio.bgmEnd = end + length
            }
            if audio.bgmStart >= edge {
                audio.bgmStart += length
            }
        }
        moveBGMBeatMarkers(fromBGMStart: bgmStartBefore)
        followOverlays(onOverlays)
    }

    /// 章ラベルの開始は、章の頭をコマの頭へ切り下げた値(applyChapterText)。
    /// その章マーカーが差し込みでずれる(threshold 以降)なら、ラベルも差し込み点から始まる部品として一緒にずらす。マーカーをずらす前に呼ぶ
    func chapterLabelFollowsMarker(_ label: TextClip, threshold: Double) -> Bool {
        guard label.template == .chapterLabel, label.start < threshold else { return false }
        let frame = 1 / Double(min(max(canvas.frameRate, 1), 120))
        return markers.contains { marker in
            marker.kind == .chapter && marker.time >= threshold && marker.time < label.start + frame + 0.001
        }
    }

    /// 章ラベル(TextTemplate.chapterLabel)を、クリップを差し込んだあとも章の終わりまで届かせる。
    /// マーカーをずらす前に呼ぶ(time と oldVideoEnd は差し込む前の出力タイムラインの秒)。
    /// 伸ばすのは、差し込み点をまたいでいて、次の章マーカーか動画の終わりに届いているラベルだけ(短くしたラベルはそのまま)。
    /// 動画の末尾に足したときは、動画の終わりに届いているラベルを伸ばす
    func extendChapterLabels(forInsertionAt time: Double, length: Double, oldVideoEnd: Double) {
        let tolerance = 0.05
        let chapterTimes: [Double] = markers.filter { $0.kind == .chapter }.map(\.time)
        for i in textClips.indices where textClips[i].template == .chapterLabel && textClips[i].start < time - 0.001 {
            // 章の頭に差し込むときは、マーカーと一緒に後ろへずれるので伸ばさない
            if chapterLabelFollowsMarker(textClips[i], threshold: time - 0.001) { continue }
            let label = textClips[i]
            // 適用時の長さは totalDuration(トランジションの重なりを含まない)なので、動画の終わりより先まであっても届いているとみなす
            let reachesVideoEnd = label.end >= oldVideoEnd - tolerance
            let extends: Bool
            if time >= oldVideoEnd - tolerance {
                extends = reachesVideoEnd
            } else {
                let nextChapter = chapterTimes.filter { $0 > label.start + tolerance }.min()
                let reachesNextChapter = nextChapter.map { abs($0 - label.end) <= tolerance } ?? false
                extends = label.end > time + tolerance && (reachesVideoEnd || reachesNextChapter)
            }
            if extends { textClips[i].duration += length }
        }
    }

    /// クリップを動画の末尾に足したあとに呼ぶ(insertTimelineGap を通らない経路。previousDuration は足す前の layoutDuration)
    func extendChapterLabelsAfterAppend(previousDuration: Double) {
        let length = layoutDuration - previousDuration
        guard length > 0.001 else { return }
        extendChapterLabels(forInsertionAt: previousDuration, length: length, oldVideoEnd: previousDuration)
    }

    /// 出力タイムライン全体の長さ(トランジションの重なりを考慮)
    var layoutDuration: Double {
        CompositionBuilder.timelineLayout(for: snapshot()).map(\.end).max() ?? totalDuration
    }

    /// タイムライン上の部品をすべて消す(クリップが無くなったとき)
    func clearTimelineItems() {
        subtitles = []
        titleCards = []
        lowerThirds = []
        textClips = []
        drawings = []
        videoEffects = []
        markers = []
        overlays = []
        narration = []
        audio.bgmStart = 0
        audio.bgmEnd = nil
    }

    /// クリップの出力タイムライン上の範囲(トランジションの重なりを考慮)
    func outputRange(ofClip id: UUID) -> (start: Double, end: Double)? {
        let layout = CompositionBuilder.timelineLayout(for: snapshot())
        if let placement = layout.first(where: { $0.clipID == id }) {
            return (placement.start, placement.end)
        }
        guard let i = index(of: id) else { return nil }
        let start = clipStartTimes()[i]
        return (start, start + clips[i].outputDuration)
    }
}

// MARK: - クリップの配置が変わったときの追従

/// クリップの配置(トリミング・順序・速度・トランジション)を変える前に取っておく、クリップごとの位置。
/// 変えた後に `EditorProject.rippleTimelineItems(from:)` へ渡すと、部品が同じ元素材の位置に付いたまま動く
struct ClipLayoutSnapshot {
    /// 1 本のクリップの出力タイムライン上の範囲(トランジションの重なりを反映)と元素材の使い方
    fileprivate struct Entry {
        let clip: Clip
        let start: Double
        let end: Double

        var id: UUID { clip.id }
        var isReversed: Bool { clip.isReversed && clip.reversedURL != nil }

        /// 元素材の使い方(トリミング・速度・逆再生)が同じか
        func usesSameSource(as other: Entry) -> Bool {
            clip.startTime == other.clip.startTime && clip.endTime == other.clip.endTime
                && clip.speed == other.clip.speed && clip.speedCurve == other.clip.speedCurve
                && isReversed == other.isReversed
        }

        /// クリップ先頭からの出力秒 → 画面に出ている元素材の時刻(逆再生は鏡像。TimelineClipView のサムネイルと同じ)
        func shownSourceTime(atOutputOffset offset: Double) -> Double {
            let source = clip.sourceTime(atOutputOffset: offset)
            return isReversed ? clip.startTime + clip.endTime - source : source
        }

        /// 画面に出ている元素材の時刻 → クリップ先頭からの出力秒。
        /// トリミング範囲の外は端の速度でそのまま延ばす(負、または出力の長さを超える値になる)
        func outputOffset(atShownSourceTime shown: Double) -> Double {
            let source = isReversed ? clip.startTime + clip.endTime - shown : shown
            if source < clip.startTime {
                let speed = clip.speedCurve.enabled ? clip.speedCurve.speed(at: 0) : clip.speed
                return (source - clip.startTime) / max(speed, 0.01)
            }
            if source > clip.endTime {
                let speed = clip.speedCurve.enabled ? clip.speedCurve.speed(at: 1) : clip.speed
                return clip.outputDuration + (source - clip.endTime) / max(speed, 0.01)
            }
            return clip.outputOffset(atSourceTime: source)
        }

        /// 元素材の時刻 shown がトリミング範囲の中にあるか
        func covers(shownSourceTime shown: Double) -> Bool {
            shown >= clip.startTime - 0.0005 && shown <= clip.endTime + 0.0005
        }
    }

    fileprivate let entries: [Entry]
}

/// 変える前の配置の時刻 → 変えた後の配置の時刻
private struct TimelineRemap {
    /// 動かした結果。clamped は新しいクリップの範囲に収めた時刻。
    /// removedHead は、部品の先頭がこの時刻にあったときに切られた長さ(変える前のタイムラインの秒。範囲の中なら 0)
    struct Mapped {
        let clamped: Double
        let removedHead: Double
        init(_ clamped: Double, removedHead: Double = 0) {
            self.clamped = clamped
            self.removedHead = removedHead
        }
    }

    /// 動かした部品の範囲
    struct Span {
        let start: Double
        let end: Double
        /// 先頭が切られた長さ(変える前のタイムラインの秒)
        let removedHead: Double
        /// 両端が別のクリップに付いていて、並べ替えで前後が入れ替わった(先頭に付いて行き、長さはそのまま)
        let swapped: Bool
        /// 頭がトランジションの重なりの中にあり、後ろのクリップに付けた(キーフレーム・単語も後ろのクリップで写す)
        var preferLater = false
    }

    /// これより短くなった部品は消す(removeTimelineRange と同じ)
    static let minimumLength = 0.2

    private let before: [ClipLayoutSnapshot.Entry]
    private let after: [ClipLayoutSnapshot.Entry]
    private let afterIndex: [UUID: Int]
    /// 変えた後にだけあるクリップ(分割でできた後ろ半分。新しい ID)
    private let addedIDs: Set<UUID>

    init(before: ClipLayoutSnapshot, after: ClipLayoutSnapshot) {
        self.before = before.entries
        self.after = after.entries
        var index: [UUID: Int] = [:]
        for (i, entry) in after.entries.enumerated() where index[entry.id] == nil {
            index[entry.id] = i
        }
        afterIndex = index
        addedIDs = Set(after.entries.map(\.id)).subtracting(before.entries.map(\.id))
    }

    /// 配置が変わっていない(動かすものがない)
    var isIdentity: Bool {
        guard before.count == after.count else { return false }
        return zip(before, after).allSatisfy { a, b in
            a.id == b.id && a.start == b.start && a.end == b.end && a.usesSameSource(as: b)
        }
    }

    /// 時刻 t を持っていたクリップ。重なり(トランジション)の中は前のクリップ。
    /// ただし preferLater(後ろのクリップの頭から始まる部品)のときは、重なりの中でも後ろのクリップ。
    /// 部品の終わり(isEnd)がクリップの切れ目にぴったりなら前のクリップに付ける
    private func oldOwner(of t: Double, isEnd: Bool, preferLater: Bool = false) -> ClipLayoutSnapshot.Entry? {
        if preferLater, !isEnd, let later = before.last(where: { $0.start <= t + 0.0005 }) { return later }
        return before.first(where: { isEnd ? t <= $0.end : t < $0.end }) ?? before.last
    }

    /// 部品 [start, end] が、トランジションの重なりの中から始まる後ろのクリップのものか(終わりが前のクリップの終わりより後ろ)。
    /// 前のクリップに付けると、並べ替え・前のクリップのトリム・トランジションの長さの変更のあと、
    /// 頭だけ前のクリップの上に残って別のクリップの上に出たり、引き伸ばされたりしていた
    func startsWithLaterClip(_ start: Double, _ end: Double) -> Bool {
        guard let i = before.firstIndex(where: { start < $0.end }), i + 1 < before.count else { return false }
        return before[i + 1].start <= start + 0.0005 && end > before[i].end + 0.0005
    }

    func map(_ t: Double, isEnd: Bool = false, preferLater: Bool = false) -> Mapped {
        guard let owner = oldOwner(of: t, isEnd: isEnd, preferLater: preferLater), let i = afterIndex[owner.id] else {
            // 持ち主のクリップが消えた(または元から無い)ときは絶対時刻のまま
            return Mapped(t)
        }
        let target = after[i]
        if t > owner.end + 0.0005 {
            // 最後のクリップより後ろ: 終わりからの距離を保つ。分割で後ろ半分(新しい ID)ができたときは、
            // 前半ではなく後ろ半分の終わりから測る(前半から測ると後ろ半分の長さだけ前へ引き寄せられ、
            // 動画の終わりの先まで続くテキスト・ナレーション・Bロールが短くなったり消えたりしていた)
            var last = i
            while last + 1 < after.count, addedIDs.contains(after[last + 1].id) { last += 1 }
            return Mapped(t + (after[last].end - owner.end))
        }
        if owner.usesSameSource(as: target) {
            // 元素材の使い方が同じなら位置のずれぶんだけ動かす(計算誤差を入れない)
            return Mapped(t + (target.start - owner.start))
        }
        let local = min(max(t - owner.start, 0), owner.clip.outputDuration)
        let shown = owner.shownSourceTime(atOutputOffset: local)
        var home = target
        var raw = target.start + target.outputOffset(atShownSourceTime: shown)
        // 分割したクリップは同じ素材の続きが隣にある。そちらの範囲にある時刻はそちらに付け替える
        if raw < target.start - 0.0005 || raw > target.end + 0.0005,
           let next = continuation(of: i, toward: raw > target.end ? 1 : -1, shownSourceTime: shown) {
            home = next
            raw = next.start + next.outputOffset(atShownSourceTime: shown)
        }
        // トリミング範囲の外に出た時刻はクリップの端に寄せる
        if raw < home.start - 0.0005 {
            // 先頭を切った: 新しい先頭までの長さが切られた(端の速度で延ばした値。速度が同じなら元の秒と一致する)
            return Mapped(home.start, removedHead: home.start - raw)
        }
        if raw > home.end + 0.0005 {
            // 終わりを切った: 元のクリップの終わり(次のクリップの始まり)までが切られた
            return Mapped(home.end, removedHead: max(0, owner.end - t))
        }
        return Mapped(raw)
    }

    private func continuation(of index: Int, toward direction: Int,
                              shownSourceTime shown: Double) -> ClipLayoutSnapshot.Entry? {
        let j = index + direction
        guard after.indices.contains(j) else { return nil }
        let base = after[index]
        let candidate = after[j]
        guard candidate.clip.url == base.clip.url, candidate.isReversed == base.isReversed,
              candidate.covers(shownSourceTime: shown) else { return nil }
        return candidate
    }

    /// 部品の範囲を動かす。短くなりすぎたら nil(minimum: 残す最低の長さ。モザイクは切れ端でも残す。もともと短いものは、切られていなければ残す)
    func span(_ start: Double, _ end: Double, minimum: Double = TimelineRemap.minimumLength) -> Span? {
        let later = startsWithLaterClip(start, end)
        let s = map(start, preferLater: later)
        let e = map(end, isEnd: true)
        let removedHead = s.removedHead
        if e.clamped < s.clamped - 0.0005 {
            // 両端が別のクリップに付いていて、並べ替えで前後が入れ替わった: 先頭に付いて行き、長さはそのまま
            let length = (end - start) - removedHead
            guard EditorProject.keepsItem(length, original: end - start, minimum: minimum) else { return nil }
            return Span(start: s.clamped, end: s.clamped + length, removedHead: removedHead, swapped: true,
                        preferLater: later)
        }
        guard EditorProject.keepsItem(e.clamped - s.clamped, original: end - start, minimum: minimum) else { return nil }
        return Span(start: s.clamped, end: e.clamped, removedHead: removedHead, swapped: false, preferLater: later)
    }

    /// 2 本以上のクリップにまたがるモザイクは、並べ替えなどでその映像が離れるときだけ、元のクリップごとに分ける
    /// (分けないと、前後が入れ替わったときに片方の映像の隠した所が見えていた)。離れないなら元のまま 1 つ
    func mosaicPieces(_ item: TextClip) -> [TextClip] {
        let owners = before.filter { min(item.end, $0.end) - max(item.start, $0.start) > 0.01 }
        guard owners.count > 1 else { return [item] }
        var pieces: [TextClip] = []
        for owner in owners {
            // 重なり(トランジション)の間は、前後どちらのクリップにも付ける
            let from = max(item.start, owner.start)
            let to = min(item.end, owner.end)
            var piece = item.mosaicSlice(from: from, to: to, newStart: from, newEnd: to) { $0 }
            if !pieces.isEmpty { piece.id = UUID() }
            pieces.append(piece)
        }
        let spans = pieces.compactMap { span($0.start, $0.end, minimum: 0.01) }
        let together = spans.count < 2 || zip(spans, spans.dropFirst()).allSatisfy { a, b in
            b.start >= a.start && b.start - a.end < 0.05
        }
        return together ? [item] : pieces
    }

    /// 部品の先頭からの相対秒で持つキーフレームを、動かした後の相対秒にする。
    /// 先頭が切られたぶんは前へずらし(KeyframeInterpolator.shifted)、速度を変えたクリップの上では
    /// 同じ元素材のコマに付いたまま伸び縮みさせる(追尾のモザイクが顔から外れないように)
    func keyframes(_ keyframes: [Keyframe], itemStart: Double, span: Span) -> [Keyframe] {
        var result = KeyframeInterpolator.shifted(keyframes, removingHead: span.removedHead)
        guard !span.swapped, !result.isEmpty else { return result }
        // 切った後の先頭の、変える前のタイムライン上の時刻
        let head = itemStart + span.removedHead
        for i in result.indices {
            result[i].time = max(0, map(head + result[i].time, preferLater: span.preferLater).clamped - span.start)
        }
        result.sort { $0.time < $1.time }
        return result
    }
}

extension EditorProject {
    /// クリップの配置(トリミング・順序・速度・トランジション)を変える前に取っておく
    func captureClipLayout() -> ClipLayoutSnapshot {
        let layout = CompositionBuilder.timelineLayout(for: snapshot())
        var entries: [ClipLayoutSnapshot.Entry] = []
        entries.reserveCapacity(clips.count)
        for (i, clip) in clips.enumerated() where i < layout.count {
            entries.append(ClipLayoutSnapshot.Entry(clip: clip, start: layout[i].start, end: layout[i].end))
        }
        return ClipLayoutSnapshot(entries: entries)
    }

    /// クリップの素材を別の動画に置き換える前に取っておく配置(置き換えたあとで rippleTimelineItems に渡す)。
    /// 素材が変わると元素材の時刻では前後の対応が取れない(ふつうの captureClipLayout だと、置き換えたクリップの上の部品が
    /// 端に寄って消えてしまう)ので、置き換えるクリップは「新しい素材の同じ開始位置から、前と同じ長さ・速度で使っていた」とみなす。
    /// これで部品はクリップの先頭からの位置をそのまま保ち、新しい動画が短くて縮んだときは右端をトリミングしたときと同じく、
    /// はみ出した部品を新しい終わりで切るか消し、後ろのクリップの部品を前へ詰める
    func captureClipLayout(replacing clipID: UUID, with replacement: Clip) -> ClipLayoutSnapshot {
        let layout = captureClipLayout()
        guard let i = layout.entries.firstIndex(where: { $0.id == clipID }) else { return layout }
        let old = layout.entries[i]
        var stand = replacement
        stand.speed = old.clip.speed
        stand.speedCurve = old.clip.speedCurve
        stand.endTime = stand.startTime + old.clip.trimmedDuration
        var entries = layout.entries
        entries[i] = ClipLayoutSnapshot.Entry(clip: stand, start: old.start, end: old.end)
        return ClipLayoutSnapshot(entries: entries)
    }

    /// 配置が変わったぶん、字幕・テキスト(モザイク含む)・手書き・オーバーレイ・ナレーション・マーカー・章タイトル・テロップを
    /// 同じ元素材の位置に付いたまま動かす。切られた区間に入った端はクリップの端に寄せ、短くなりすぎた部品は消す。
    /// keepingAudioLength: 速度の変更のとき true。ナレーション・効果音は速さが変わらないので、長さはそのままで開始位置だけ動かす
    /// (縮めると話の後半が切れ、0.2 秒より短くなると消えていた)
    func rippleTimelineItems(from snapshot: ClipLayoutSnapshot, keepingAudioLength: Bool = false) {
        let remap = TimelineRemap(before: snapshot, after: captureClipLayout())
        guard !remap.isIdentity else { return }
        // 端を縮めたときに、そこを隠していたモザイクを覚えておく
        var before = self.snapshot()
        before.clips = snapshot.entries.map(\.clip)
        defer { rememberHidden(in: before) }
        let bgmStartBefore = audio.bgmStart

        // 被写体フラッシュ(クリップの出力上の先頭からの秒で持つ)も、頭のトリミング・速度の変更で同じ素材のコマに付いたまま動かす
        // (Models.swift の Clip.keepSubjectFlashSource。変わったクリップだけ書き戻す)
        for entry in snapshot.entries {
            guard let i = clips.firstIndex(where: { $0.id == entry.id }) else { continue }
            var updated = clips[i]
            if updated.keepSubjectFlashSource(from: entry.clip) {
                clips[i] = updated
            }
        }

        subtitles = subtitles.compactMap { cue in
            guard let span = remap.span(cue.start, cue.end) else { return nil }
            var result = cue
            result.start = span.start
            result.end = span.end
            // 字幕の範囲から出た単語(並べ替えで散ったもの)は消す(単語が無ければ標準の描画になる)
            result.words = cue.words.compactMap { word in
                let ws = remap.map(word.start, preferLater: span.preferLater).clamped
                let we = remap.map(word.end, isEnd: true).clamped
                guard we > ws, ws >= span.start - 0.0005, we <= span.end + 0.0005 else { return nil }
                var w = word
                w.start = ws
                w.end = we
                return w
            }
            // 前のクリップを縮めて、ずれただけなら、言葉の時刻は合ったまま
            result.cutTimed = cue.cutTimed && result.words.count == cue.words.count && abs(result.duration - cue.duration) < 0.001
            return result
        }
        titleCards = titleCards.compactMap { card in
            guard let span = remap.span(card.start, card.end) else { return nil }
            var result = card
            result.start = span.start
            result.duration = span.end - span.start
            return result
        }
        lowerThirds = lowerThirds.compactMap { item in
            guard let span = remap.span(item.start, item.end) else { return nil }
            var result = item
            result.start = span.start
            result.duration = span.end - span.start
            return result
        }
        // キーフレームは部品の先頭からの秒なので、先頭が切られたぶん前へずらし、速度を変えたクリップの上では伸び縮みさせる
        // 重ねた素材(ワイプ)の上のモザイクは分けず、最後に素材と一緒に動かす
        // (素材は分けずに動くので、分けると素材に映った顔が途中から見えていた)
        let onOverlays = mosaicsOnOverlays(clips: snapshot.entries.map { $0.clip })
        let whole = Set(onOverlays.map { $0.item.id })
        let carried: [TextClip] = textClips.flatMap { item -> [TextClip] in
            guard item.isMosaic, !whole.contains(item.id) else { return [item] }
            return remap.mosaicPieces(item)
        }
        textClips = carried.compactMap { item in
            // モザイクは短い切れ端も残す(消すと、その一瞬だけ顔が映る)
            guard let span = remap.span(item.start, item.end,
                                        minimum: item.isMosaic ? 0.01 : TimelineRemap.minimumLength) else { return nil }
            var result = item
            result.start = span.start
            result.duration = span.end - span.start
            result.keyframes = remap.keyframes(item.keyframes, itemStart: item.start, span: span)
            return result
        }
        drawings = drawings.compactMap { item in
            guard let span = remap.span(item.start, item.end) else { return nil }
            var result = item
            result.start = span.start
            result.duration = span.end - span.start
            return result
        }
        videoEffects = videoEffects.compactMap { item in
            guard let span = remap.span(item.start, item.end) else { return nil }
            var result = item
            result.start = span.start
            result.duration = span.end - span.start
            return result
        }
        markers = markers.map { marker in
            // BGM の拍は曲に付いたまま(下で BGM の範囲と一緒に動かす)。クリップの音から付けた拍は映像に付いて動く
            if marker.fromBGM { return marker }
            var result = marker
            result.time = remap.map(marker.time).clamped
            return result
        }
        overlays = overlays.compactMap { item in
            guard let span = remap.span(item.start, item.end) else { return nil }
            var result = item
            result.start = span.start
            result.duration = span.end - span.start
            if !item.isImage {
                // 動画は素材上の開始位置も一緒にずらし、素材の残りより長くはしない
                result.sourceStart = item.sourceStart + span.removedHead * item.speed
                result.duration = min(result.duration, max(TimelineRemap.minimumLength, result.maxDuration))
            }
            result.keyframes = remap.keyframes(item.keyframes, itemStart: item.start, span: span)
            return result
        }
        narration = narration.compactMap { item in
            if keepingAudioLength {
                var result = item
                result.start = remap.map(item.start).clamped
                return result
            }
            guard let span = remap.span(item.start, item.end) else { return nil }
            var result = item
            result.start = span.start
            result.duration = span.end - span.start
            // 追加した曲は、頭の映像を縮めても曲の頭から鳴らす(前はイントロが欠けた)
            if !item.isMusic {
                result.sourceStart = item.sourceStart + span.removedHead
            }
            return result
        }
        // 一部だけに流している BGM の範囲も、同じ映像の位置に付いたまま動かす(最後までの終わりはそのまま)
        if audio.bgmURL != nil, audio.bgmIsPartial {
            let oldStart = audio.bgmStart
            if let end = audio.bgmEnd {
                if keepingAudioLength {
                    let start = remap.map(oldStart).clamped
                    audio.bgmStart = start
                    audio.bgmEnd = start + max(AudioSettings.bgmMinimumLength, end - oldStart)
                } else if let span = remap.span(oldStart, end) {
                    audio.bgmStart = span.start
                    audio.bgmEnd = max(span.start + AudioSettings.bgmMinimumLength, span.end)
                } else {
                    removeBGMForEmptyRange()
                }
            } else {
                audio.bgmStart = remap.map(oldStart).clamped
                removeBGMIfStartsPastEnd()
            }
        }
        moveBGMBeatMarkers(fromBGMStart: bgmStartBefore)
        followOverlays(onOverlays)

        sortSubtitles()
        titleCards.sort { $0.start < $1.start }
        lowerThirds.sort { $0.start < $1.start }
        sortTextClips()
        drawings.sort { $0.start < $1.start }
        videoEffects.sort { $0.start < $1.start }
        sortMarkers()
        sortOverlays()
        sortNarration()
    }
}
