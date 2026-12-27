import Foundation

/// 「5分に収める」: 決められた長さを少し超えた動画を、静かな所だけを詰めて、ちょうどに収める。
/// 話している所・必ず残す場面・AI が残した見どころ・声・重ねた動画には触れない。
/// 静かな所だけでは届かないときは、何も変えないで、あと何秒長いかを返す。
/// (前は、1 秒だけ超えた動画でも書き出せず、自分で切る所を探すか、プランを変えるしかなかった)
enum LengthFit {
    typealias Range = (start: Double, end: Double)

    enum Outcome {
        case done(Result)
        /// 静かな所を全部詰めても、まだ seconds 秒長い
        case short(seconds: Double)
    }

    struct Result {
        var snapshot: ProjectSnapshot
        /// 短くした秒数
        var removed: Double
        /// 詰めた所(詰める前の動画の秒。時刻順)
        var cuts: [Range]
    }

    /// 詰めてもよい所
    struct Place {
        enum Kind {
            /// クリップの頭か終わりの静かな所。もともと絵が切り替わる所なので、詰めても目立たない
            case edge
            /// クリップの途中の、静かな間
            case inside
            /// 音の無い(または波の音のように変わらない)場面の終わり
            case shot
        }

        var kind: Kind
        /// クリップの番号
        var clip: Int
        /// 出力の秒
        var start: Double
        var end: Double
        /// 端のとき、クリップの終わりの側か
        var atEnd = false
        /// ゆとりを残して詰められる秒数と、言葉の頭や終わりにかからないぎりぎりまで詰める秒数
        var gentle: Double
        var tight: Double

        /// amount 秒だけ詰めるときの区間
        func range(_ amount: Double) -> Range {
            if kind == .inside {
                let middle = (start + end) / 2
                return (start: middle - amount / 2, end: middle + amount / 2)
            }
            return atEnd ? (start: end - amount, end: end) : (start: start, end: start + amount)
        }
    }

    /// 詰めると困るもの。canLose: 短くなってもよい秒数(0 = 少しも触れない)
    struct Guarded {
        var start: Double
        var end: Double
        var canLose: Double
    }

    enum Sound {
        /// 音が無い(写真・消してある音・音の無い動画)
        case none
        /// 20 ms ごとの音の大きさ(dBFS)
        case levels([Float])
    }

    /// これより短く詰めても意味がない秒数。途中を切るときは、短すぎると絵が一瞬とんだだけに見える
    private static let leastAtEdge = 0.02
    private static let leastInside = 0.3

    // MARK: - 作品

    /// いまの作品を limit 秒に収める。詰めた所は、おまかせ編集の記録にも残す(あとで「戻す」ときのため)
    static func fitProject(_ snapshot: ProjectSnapshot, to limit: Double,
                           progress: (@MainActor (_ done: Int, _ total: Int) -> Void)? = nil) async throws -> Outcome {
        let outcome = try await fit(snapshot, to: limit, keeps: keeps(in: snapshot), progress: progress)
        guard case .done(var made) = outcome else { return outcome }
        made.snapshot.autoEditReport = noted(made.cuts, before: snapshot, after: made.snapshot)
        return .done(made)
    }

    /// keeps: 触れてはいけない所(出力の秒)。onBeat: 曲の拍に合わせてあるか(詰めた所より後ろは拍からずれるので、後ろから詰める)
    static func fit(_ snapshot: ProjectSnapshot, to limit: Double, keeps: [Range], onBeat: Bool? = nil,
                    progress: (@MainActor (_ done: Int, _ total: Int) -> Void)? = nil) async throws -> Outcome {
        let total = CompositionBuilder.playbackDuration(for: snapshot)
        let over = total - limit
        guard over > 0.005 else { return .done(Result(snapshot: snapshot, removed: 0, cuts: [])) }
        // 半分近くも長いときは、間を詰めるだけでは届かない(長い動画の音を、むだに調べない)
        guard over <= total * 0.4 else { return .short(seconds: over) }
        let found = try await places(in: snapshot, progress: progress)
        try Task.checkCancellation()
        return fit(snapshot, to: limit, places: found, keeps: keeps,
                   onBeat: onBeat ?? (snapshot.autoEditReport?.recipe?.settings.useBGMBeats == true))
    }

    static func fit(_ snapshot: ProjectSnapshot, to limit: Double, places: [Place], keeps: [Range], onBeat: Bool) -> Outcome {
        let total = CompositionBuilder.playbackDuration(for: snapshot)
        let items = guards(in: snapshot, keeps: keeps)
        // 1 つのクリップから取るのは 4 割まで。1.2 秒より短くはしない
        let room = CompositionBuilder.timelineLayout(for: snapshot).map { place -> Double in
            let length = place.end - place.start
            return max(0, min(length * 0.4, length - 1.2))
        }
        var need = total - limit
        // 詰めた長さと、短くなった長さは、コマや切り替えの重なりの分だけ違うことがある
        for _ in 0..<4 {
            let chosen = choose(places, guards: items, room: room, need: need, onBeat: onBeat)
            guard chosen.missing <= 0.0005 else { return .short(seconds: chosen.missing) }
            guard let made = removing(chosen.cuts, from: snapshot) else { break }
            let length = CompositionBuilder.playbackDuration(for: made)
            if length <= limit + 0.005 {
                return .done(Result(snapshot: made, removed: total - length, cuts: chosen.cuts))
            }
            need += length - limit + 0.005
        }
        return .short(seconds: total - limit)
    }

    // MARK: - 選ぶ

    /// 目立たない所から順に、need 秒になるまで選ぶ。missing: 足りない秒数
    static func choose(_ places: [Place], guards: [Guarded], room: [Double], need: Double,
                       onBeat: Bool = false) -> (cuts: [Range], missing: Double) {
        var taken = [Double](repeating: 0, count: places.count)
        var lost = [Double](repeating: 0, count: guards.count)
        var used = [Double](repeating: 0, count: room.count)
        var left = need
        let near = places.map { place in
            guards.indices.filter { guards[$0].start < place.end && guards[$0].end > place.start }
        }

        /// places[index] を length 秒詰めたときに、守るものが失う秒数の増え方。だめなら nil
        func losses(_ index: Int, _ length: Double) -> [(item: Int, more: Double)]? {
            func overlap(_ range: Range, _ item: Guarded) -> Double {
                max(0, min(range.end, item.end) - max(range.start, item.start))
            }
            let before = places[index].range(taken[index])
            let after = places[index].range(length)
            var result: [(item: Int, more: Double)] = []
            for item in near[index] {
                let more = overlap(after, guards[item]) - (taken[index] > 0 ? overlap(before, guards[item]) : 0)
                guard more > 0.0005 else { continue }
                if lost[item] + more > guards[item].canLose + 0.0005 { return nil }
                result.append((item: item, more: more))
            }
            return result
        }

        let steps: [(kind: Place.Kind, isTight: Bool)] = [(.edge, false), (.inside, false), (.shot, false),
                                                          (.edge, true), (.inside, true), (.shot, true)]
        for step in steps where left > 0.0005 {
            func capacity(_ index: Int) -> Double {
                step.isTight ? max(places[index].tight, places[index].gentle) : places[index].gentle
            }
            let order = places.indices
                .filter { places[$0].kind == step.kind && capacity($0) - taken[$0] >= leastAtEdge }
                .sorted { a, b in
                    if onBeat { return places[a].start > places[b].start }
                    let x = capacity(a) - taken[a], y = capacity(b) - taken[b]
                    return abs(x - y) > 0.001 ? x > y : places[a].start < places[b].start
                }
            for index in order where left > 0.0005 {
                let clip = places[index].clip
                guard room.indices.contains(clip) else { continue }
                let most = min(capacity(index) - taken[index], room[clip] - used[clip])
                let least = max(leastAtEdge, (step.kind == .inside ? leastInside : 0) - taken[index])
                var amount = min(most, max(left, least))
                // 字幕などが短くなりすぎるときは、詰める長さを減らしてみる
                for _ in 0..<4 {
                    guard amount >= least - 0.0005, amount <= most + 0.0005 else { break }
                    if let more = losses(index, taken[index] + amount) {
                        for loss in more { lost[loss.item] += loss.more }
                        taken[index] += amount
                        used[clip] += amount
                        left -= amount
                        break
                    }
                    amount /= 2
                }
            }
        }
        let cuts = places.indices.filter { taken[$0] > 0 }.map { places[$0].range(taken[$0]) }.sorted { $0.start < $1.start }
        return (cuts, max(0, left))
    }

    // MARK: - 守るもの

    static func guards(in snapshot: ProjectSnapshot, keeps: [Range]) -> [Guarded] {
        var result = keeps.map { Guarded(start: $0.start, end: $0.end, canLose: 0) }
        func add(_ start: Double, _ end: Double, canLose: Double, margin: Double = 0) {
            guard start.isFinite, end.isFinite, end > start else { return }
            result.append(Guarded(start: start - margin, end: end + margin, canLose: max(0, canLose)))
        }
        /// 長く出しておくもの(ロゴや、ずっと出ている名前)だけは、4 分の 1 まで短くしてよい
        func shown(_ length: Double) -> Double { length >= 4 ? length / 4 : 0 }

        for cue in snapshot.subtitles {
            let length = cue.end - cue.start
            add(cue.start, cue.end, canLose: min(length / 4, length - 0.8))
            for word in cue.words {
                let length = word.end - word.start
                add(word.start, word.end, canLose: min(length * 0.6, length - 0.06))
            }
        }
        for item in snapshot.textClips {
            // モザイクは、隠している映像と一緒に短くなる
            add(item.start, item.end, canLose: item.isMosaic ? item.duration - 0.05 : shown(item.duration))
        }
        for item in snapshot.overlays {
            // 重ねた動画は、途中を詰めると、下の動画とずれる
            add(item.start, item.end, canLose: item.isImage ? shown(item.duration) : 0)
        }
        // 追加した曲は、動画と同じだけ短くなってよい。声や効果音は、終わりが切れる
        for item in snapshot.narration where !item.isMusic { add(item.start, item.end, canLose: 0, margin: 0.12) }
        for item in snapshot.titleCards { add(item.start, item.end, canLose: 0) }
        for item in snapshot.lowerThirds { add(item.start, item.end, canLose: shown(item.duration)) }
        for item in snapshot.drawings { add(item.start, item.end, canLose: shown(item.duration)) }
        for item in snapshot.videoEffects { add(item.start, item.end, canLose: shown(item.duration)) }
        for marker in snapshot.markers where !marker.fromBGM { add(marker.time - 0.05, marker.time + 0.05, canLose: 0) }
        return result
    }

    /// 必ず残す場面・案件で言う約束の言葉・AI が残した見どころ(出力の秒)
    static func keeps(in snapshot: ProjectSnapshot) -> [Range] {
        guard let report = snapshot.autoEditReport, let original = report.original.first else {
            return AutoEditScenes.outputRanges(of: SponsorCheck.mustSayKeeps(snapshot.sponsorBrief, snapshot: snapshot),
                                               originals: snapshot.clips, in: snapshot)
        }
        var hints = SponsorCheck.mustSayKeeps(snapshot.sponsorBrief, snapshot: original)
        if let recipe = report.recipe { hints += recipe.keeps + (recipe.restoredKeeps ?? []) }
        hints += Self.hints(for: report.moments ?? [], in: original.clips)
        return AutoEditScenes.outputRanges(of: AutoEditScenes.merged(hints), originals: original.clips, in: snapshot)
    }

    static func hints(for moments: [AutoEditReport.Moment], in clips: [Clip]) -> [AutoEditShotHint] {
        moments.compactMap { moment in
            guard clips.indices.contains(moment.clip), moment.end > moment.start else { return nil }
            return AutoEditShotHint(clipID: clips[moment.clip].id, start: moment.start, end: moment.end)
        }
    }

    // MARK: - 静かな所を探す

    /// 音を調べて、詰めてもよい所を集める。音を読めないクリップには触れない
    static func places(in snapshot: ProjectSnapshot,
                       progress: (@MainActor (_ done: Int, _ total: Int) -> Void)? = nil) async throws -> [Place] {
        let layout = CompositionBuilder.timelineLayout(for: snapshot)
        var result: [Place] = []
        for (index, clip) in snapshot.clips.enumerated() where layout.indices.contains(index) {
            try Task.checkCancellation()
            await progress?(index, snapshot.clips.count)
            var sound = Sound.none
            if !clip.isStill, clip.hasAudio, !clip.isMuted, clip.audio.volume > 0.01, snapshot.audio.originalVolume > 0.01 {
                do {
                    sound = .levels(try await AudioAnalysis.levels(in: clip.url, start: clip.startTime, end: clip.endTime))
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    try Task.checkCancellation()
                    continue
                }
            }
            result += places(at: index, in: snapshot, from: layout[index].start, to: layout[index].end, sound: sound)
        }
        return result
    }

    /// 1 つのクリップの、詰めてもよい所。from・to: 出力の秒
    static func places(at index: Int, in snapshot: ProjectSnapshot, from: Double, to: Double, sound: Sound) -> [Place] {
        let clips = snapshot.clips
        let clip = clips[index]
        let length = to - from
        guard length > 1.2, !clip.isReversed, !clip.speedCurve.enabled, clip.multicam.angles.isEmpty else { return [] }
        let isLast = index == clips.count - 1

        /// つなぎ目 k(クリップ k と k+1 の間)で絵が切り替わるか。同じ動画を分けただけの所・トランジションや音のはみ出しがある所は使わない
        func isCut(_ k: Int) -> Bool {
            guard k >= 0, k + 1 < clips.count else { return true }
            let a = clips[k], b = clips[k + 1]
            if a.transition.isActive || a.audio.audioTailOut > 0 || b.audio.audioLeadIn > 0 { return false }
            let continues = !a.isStill && !b.isStill && a.isReversed == b.isReversed
                && ClipOrigin.key(a) == ClipOrigin.key(b) && abs(b.startTime - a.endTime) < 0.05
            return !continues
        }
        let cutsAtHead = isCut(index - 1) && clip.audio.audioLeadIn == 0
        let cutsAtEnd = isCut(index) && clip.audio.audioTailOut == 0
        // トランジションの重なりの近くは切らない(removeOutputRanges と同じ)
        let headOverlap = index > 0 && clips[index - 1].transition.isActive
            ? 2 * CompositionBuilder.transitionOverlap(from: clips[index - 1], to: clip) + 0.1 : 0
        let endOverlap = !isLast && clip.transition.isActive
            ? 2 * CompositionBuilder.transitionOverlap(from: clip, to: clips[index + 1]) + 0.1 : 0

        /// 音の無い場面・音の変わらない場面は、終わりを少しだけ
        func shot(quiet: Double) -> [Place] {
            guard cutsAtEnd else { return [] }
            let most = max(0, min(length - 1.2, quiet))
            // 動画のいちばん終わりは、ほかに詰める所が無いときだけ
            return [Place(kind: .shot, clip: index, start: from, end: to, atEnd: true,
                          gentle: isLast ? 0 : min(0.5, length * 0.08, most), tight: min(clip.isStill ? 1.5 : 2, length * 0.2, most))]
        }

        guard case .levels(let levels) = sound else { return shot(quiet: length) }
        let heard = threshold(levels)
        let runs = AudioAnalysis.silenceRanges(levels: levels, window: AudioAnalysis.silenceWindow, origin: clip.startTime,
                                               limit: clip.endTime, thresholdDB: heard.limit, minimumDuration: 0.2, padding: 0)
            .map { (start: from + clip.outputOffset(atSourceTime: $0.start), end: from + clip.outputOffset(atSourceTime: $0.end)) }
        let edge = 0.03
        if heard.isSteady || runs.contains(where: { $0.start <= from + edge && $0.end >= to - edge }) {
            guard let last = runs.last, last.end >= to - edge, last.end - last.start >= 0.3 else { return [] }
            return shot(quiet: last.start <= from + edge ? length : last.end - last.start - 0.16)
        }

        var result: [Place] = []
        for run in runs {
            let touchesHead = run.start <= from + edge
            let touchesEnd = run.end >= to - edge
            if touchesHead, cutsAtHead {
                result.append(Place(kind: .edge, clip: index, start: from, end: run.end,
                                    gentle: run.end - from - 0.25, tight: run.end - from - 0.16))
            } else if touchesEnd, cutsAtEnd {
                // 動画の終わりの余韻は残す
                result.append(Place(kind: .edge, clip: index, start: run.start, end: to, atEnd: true,
                                    gentle: to - run.start - (isLast ? 1 : 0.25), tight: to - run.start - (isLast ? 0.5 : 0.16)))
            } else {
                let start = max(run.start, from + headOverlap)
                let end = min(run.end, to - endOverlap)
                let quiet = end - start
                guard quiet >= 0.62 else { continue }
                result.append(Place(kind: .inside, clip: index, start: start, end: end,
                                    gentle: quiet >= 1.15 ? min(4, quiet - 0.5) : 0, tight: min(4, quiet - 0.32)))
            }
        }
        return result
    }

    /// 静かと見なす大きさ(dBFS)。まわりがうるさい所で撮った動画では、話していない間も静かにはならないので、
    /// その動画の中でいちばん静かな辺りから決める。isSteady: 大きさがほとんど変わらない(波・街・機械の音など)
    static func threshold(_ levels: [Float]) -> (limit: Float, isSteady: Bool) {
        let sorted = levels.sorted()
        guard !sorted.isEmpty else { return (-43, true) }
        func level(_ share: Double) -> Float { sorted[Int(Double(sorted.count - 1) * share)] }
        let floor = level(0.1)
        let loud = level(0.95)
        if loud - floor < 12 { return (max(-43, floor + 5), true) }
        return (max(-43, min(floor + 6, loud - 10, -26)), false)
    }

    // MARK: - 詰める

    /// 作品のコピーから取り除く。字幕やモザイクが消えるときは nil
    static func removing(_ cuts: [Range], from snapshot: ProjectSnapshot) -> ProjectSnapshot? {
        let draft = EditorProject()
        draft.restore(snapshot)
        // 言葉には触れていないので、字幕の文は変えない
        guard draft.removeOutputRanges(cuts, updateCaptionText: false) > 0, !draft.clips.isEmpty else { return nil }
        let after = draft.snapshot()
        return AutoEditQuickEditor.preservesItems(before: snapshot, after: after) ? after : nil
    }

    // MARK: - 記録

    /// 詰めた所を、元の動画の区間と理由にする(結果の画面の「カットした場面」)
    static func reasons(for cuts: [Range], in snapshot: ProjectSnapshot, originals: [Clip]) -> [AutoEditReport.Reason] {
        let layout = CompositionBuilder.timelineLayout(for: snapshot)
        let origins = ClipOrigin.assign(snapshot.clips, to: originals)
        var result: [AutoEditReport.Reason] = []
        for (index, clip) in snapshot.clips.enumerated() where layout.indices.contains(index) && !clip.isStill {
            guard let origin = origins[index] else { continue }
            let place = layout[index]
            for cut in cuts {
                let start = max(cut.start, place.start)
                let end = min(cut.end, place.end)
                guard end - start > 0.005 else { continue }
                let a = clip.sourceTime(atOutputOffset: start - place.start)
                let b = clip.sourceTime(atOutputOffset: end - place.start)
                guard b > a else { continue }
                result.append(AutoEditReport.Reason(clip: origin, start: a, end: b,
                                                    text: String(localized: "短くするために詰めた場面"), kind: "shorter"))
            }
        }
        return result
    }

    /// 詰めた所を書き足した記録。書いておかないと、自分で切った所と見分けが付かない
    private static func noted(_ cuts: [Range], before: ProjectSnapshot, after: ProjectSnapshot) -> AutoEditReport? {
        guard var report = before.autoEditReport, let original = report.original.first, !cuts.isEmpty else { return after.autoEditReport }
        let found = reasons(for: cuts, in: before, originals: original.clips)
        if var recipe = report.recipe {
            let known = AutoEditQuickEditor.remainingAutomaticCuts(
                recipe.automaticCuts ?? AutoEditQuickEditor.automaticHints(from: report), current: before.clips, original: original)
            recipe.automaticCuts = AutoEditScenes.merged(known + found.map {
                AutoEditShotHint(clipID: original.clips[$0.clip].id, start: $0.start, end: $0.end)
            })
            // 分かれてできた切れ端も、あとの「もう少し短く」で直せるように
            let old = Set(before.clips.map(\.id))
            let editable = Set(recipe.editableClipIDs ?? before.clips.map(\.id))
            recipe.editableClipIDs = after.clips.map(\.id).filter { editable.contains($0) || !old.contains($0) }
            report.recipe = recipe
        }
        report.reasons += found
        return report
    }
}
