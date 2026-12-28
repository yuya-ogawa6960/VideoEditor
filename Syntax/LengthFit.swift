import Foundation

/// 「5分に収める」: 決められた長さを少し超えた動画を、静かな所だけを詰めて、ちょうどに収める。
/// 話している所・必ず残す場面・AI が残した見どころ・声・重ねた動画には触れない。
/// 静かな所だけでは届かないときは、何も変えないで、あと何秒長いかを返す。
/// (前は、1 秒だけ超えた動画でも書き出せず、自分で切る所を探すか、プランを変えるしかなかった)
enum LengthFit {
    typealias Range = (start: Double, end: Double)

    enum Outcome {
        case done(Result)
        /// まだ seconds 秒長い。besidesQuiet: 静かな所を全部詰めても、そのほかに seconds 秒か(false なら、静かな所も入れて seconds 秒)
        case short(seconds: Double, besidesQuiet: Bool)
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
    /// 絵が切り替わったあと、これより短い切れ端は残さない(一瞬だけ映って、ちらついて見える)
    private static let leastShown = 0.7
    /// これより小さい音は、聞こえないとみなす(dBFS)
    private static let silence: Float = -43

    /// ceiling 秒を超えないように作るときに、目ざす長さ。場面を選んで組み立てると、目ざした長さより 3% ほど長くなることがある
    static func aim(under ceiling: Double) -> Double { ceiling / 1.03 - min(1, ceiling * 0.02) }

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
        guard over <= total * 0.4 else { return .short(seconds: over, besidesQuiet: false) }
        let found = try await places(in: snapshot, progress: progress)
        try Task.checkCancellation()
        return fit(snapshot, to: limit, places: found, keeps: keeps,
                   onBeat: onBeat ?? (snapshot.autoEditReport?.recipe?.settings.useBGMBeats == true))
    }

    static func fit(_ snapshot: ProjectSnapshot, to limit: Double, places: [Place], keeps: [Range], onBeat: Bool) -> Outcome {
        let total = CompositionBuilder.playbackDuration(for: snapshot)
        let items = guards(in: snapshot, keeps: keeps)
        let places = split(places, around: items)
        // 1 つのクリップから取るのは 4 割まで。1.2 秒より短くはしない
        let room = CompositionBuilder.timelineLayout(for: snapshot).map { place -> Double in
            let length = place.end - place.start
            return max(0, min(length * 0.4, length - 1.2))
        }
        var need = total - limit
        // 詰めた長さと、短くなった長さは、コマや切り替えの重なりの分だけ違うことがある
        for _ in 0..<4 {
            let chosen = choose(places, guards: items, room: room, need: need, onBeat: onBeat)
            guard chosen.missing <= 0.0005 else { return .short(seconds: chosen.missing, besidesQuiet: true) }
            guard let made = removing(chosen.cuts, from: snapshot) else { break }
            let length = CompositionBuilder.playbackDuration(for: made)
            if length <= limit + 0.005 {
                return .done(Result(snapshot: made, removed: total - length, cuts: chosen.cuts))
            }
            need += length - limit + 0.005
        }
        return .short(seconds: total - limit, besidesQuiet: false)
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

        /// places[index] を length 秒詰めると、ほかの詰めた所との間に、一瞬だけ映る切れ端ができるか
        /// (間の途中の小さな音や、短いひとことの前と後ろを、両方とも詰めたとき。絵が切り替わる所の両側は、くっつくのでよい)
        func leavesFlash(_ index: Int, _ length: Double) -> Bool {
            let range = places[index].range(length)
            return places.indices.contains { other in
                guard other != index, taken[other] > 0 else { return false }
                let cut = places[other].range(taken[other])
                let gap = max(range.start - cut.end, cut.start - range.end)
                return gap < leastShown - 0.0005 && abs(gap) > 0.0005
            }
        }

        /// places[index] を length 秒詰めたときに、守るものが失う秒数の増え方。だめなら nil
        func losses(_ index: Int, _ length: Double) -> [(item: Int, more: Double)]? {
            if leavesFlash(index, length) { return nil }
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
        // 追加した曲は、動画と同じだけ短くなってよい(消えはしない)。声や効果音は、終わりが切れる
        for item in snapshot.narration {
            if item.isMusic {
                add(item.start, item.end, canLose: item.duration >= 4 ? item.duration - 1 : 0)
            } else {
                add(item.start, item.end, canLose: 0, margin: 0.12)
            }
        }
        for item in snapshot.titleCards { add(item.start, item.end, canLose: 0) }
        for item in snapshot.lowerThirds { add(item.start, item.end, canLose: shown(item.duration)) }
        for item in snapshot.drawings { add(item.start, item.end, canLose: shown(item.duration)) }
        // 作り方で付けた効果は、映像と一緒に短くなってよい
        let added = Set(snapshot.autoEditReport?.additions?.effects ?? [])
        for item in snapshot.videoEffects where !added.contains(item.id) { add(item.start, item.end, canLose: shown(item.duration)) }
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

        /// つなぎ目 k(クリップ k と k+1 の間)で絵が切り替わるか。同じ動画を分けただけの所は別
        func changesPicture(_ k: Int) -> Bool {
            guard k >= 0, k + 1 < clips.count else { return true }
            let a = clips[k], b = clips[k + 1]
            let continues = !a.isStill && !b.isStill && a.isReversed == b.isReversed
                && ClipOrigin.key(a) == ClipOrigin.key(b) && abs(b.startTime - a.endTime) < 0.05
            return !continues
        }
        /// つなぎ目 k の端を詰めてもよいか(トランジションや音のはみ出しがある所は別)
        func isCut(_ k: Int) -> Bool {
            guard k >= 0, k + 1 < clips.count else { return true }
            if clips[k].transition.isActive || clips[k].audio.audioTailOut > 0 || clips[k + 1].audio.audioLeadIn > 0 { return false }
            return changesPicture(k)
        }
        let cutsAtHead = isCut(index - 1) && clip.audio.audioLeadIn == 0
        let cutsAtEnd = isCut(index) && clip.audio.audioTailOut == 0
        /// つなぎ目 k のトランジションの近くの、切らない長さ(重なりの 2 倍は removeOutputRanges と同じ。重ならないつなぎ方でも、
        /// 切り替わっている間に見えている所は切らない)
        func margin(_ k: Int) -> Double {
            guard k >= 0, k + 1 < clips.count, clips[k].transition.isActive else { return 0 }
            return max(2 * CompositionBuilder.transitionOverlap(from: clips[k], to: clips[k + 1]), clips[k].transition.duration) + 0.1
        }
        let headMargin = margin(index - 1)
        let endMargin = margin(index)

        /// 話していない場面(quiet: 終わりの、話していない長さ)は、終わりを少しだけ
        func shot(quiet: Double) -> [Place] {
            guard cutsAtEnd else { return [] }
            let most = max(0, min(length - 1.2, quiet))
            // 動画のいちばん終わりは、ほかに詰める所が無いときだけ
            return [Place(kind: .shot, clip: index, start: from, end: to, atEnd: true,
                          gentle: isLast ? 0 : min(0.5, length * 0.08, most), tight: min(clip.isStill ? 1.5 : 2, length * 0.2, most))]
        }

        guard case .levels(let levels) = sound else { return shot(quiet: length) }
        if isSilent(levels) {
            // ほとんど何も聞こえないクリップでも、終わりにひとことだけ話していることがある
            guard let sounded = lastSound(levels) else { return shot(quiet: length) }
            let quiet = length - clip.outputOffset(atSourceTime: clip.startTime + sounded)
            return quiet >= 0.6 ? shot(quiet: quiet - 0.25) : []
        }
        var runs: [Range] = []
        if let limit = quietLimit(levels) {
            runs = AudioAnalysis.silenceRanges(levels: levels, window: AudioAnalysis.silenceWindow, origin: clip.startTime,
                                               limit: clip.endTime, thresholdDB: limit, minimumDuration: 0.2, padding: 0)
                .map { (start: from + clip.outputOffset(atSourceTime: $0.start), end: from + clip.outputOffset(atSourceTime: $0.end)) }
        }
        let edge = 0.03
        // ほとんど音のしない場面(ときどき物音がするだけ)
        if runs.contains(where: { $0.start <= from + edge && $0.end >= to - edge }) { return shot(quiet: length) }
        var result: [Place] = []
        if runs.last.map({ $0.end < to - edge }) ?? true {
            // まわりがうるさい所で、話が終わったあと(波・街・機械の音だけの所)
            let calm = to - from - clip.outputOffset(atSourceTime: clip.endTime - calmTail(levels))
            if calm >= 1 { result += shot(quiet: calm - 0.5) }
        }
        for run in runs {
            let touchesHead = run.start <= from + edge
            let touchesEnd = run.end >= to - edge
            if touchesHead, cutsAtHead {
                let quiet = run.end - from
                result.append(Place(kind: .edge, clip: index, start: from, end: run.end,
                                    gentle: min(4, quiet - 0.25), tight: max(min(4, quiet - 0.16), quiet * 0.6)))
            } else if touchesEnd, cutsAtEnd {
                // 動画の終わりの余韻は残す
                let quiet = to - run.start
                result.append(Place(kind: .edge, clip: index, start: run.start, end: to, atEnd: true,
                                    gentle: min(4, quiet - (isLast ? 1 : 0.25)),
                                    tight: max(min(4, quiet - (isLast ? 0.5 : 0.16)), quiet * (isLast ? 0 : 0.6))))
            } else {
                // 絵が切り替わるすぐそばで切ると、切れ端が一瞬だけ映る
                let start = max(run.start, from + max(headMargin, changesPicture(index - 1) ? leastShown : 0))
                let end = min(run.end, to - max(endMargin, changesPicture(index) ? leastShown : 0))
                if let place = pause(index, start, end) { result.append(place) }
            }
        }
        return result
    }

    /// 途中の間。短すぎるときは nil
    private static func pause(_ clip: Int, _ start: Double, _ end: Double) -> Place? {
        let quiet = end - start
        guard quiet >= 0.62 else { return nil }
        // 止め忘れのような長い間は、足りないときには 6 割まで詰める
        return Place(kind: .inside, clip: clip, start: start, end: end,
                     gentle: quiet >= 1.15 ? min(4, quiet - 0.5) : 0, tight: max(min(4, quiet - 0.32), quiet * 0.6))
    }

    /// 触れてはいけないもの(効果音・声・題名など)が間の途中にあるときは、その前と後ろに分ける
    /// (分けないと、真ん中に小さな音が 1 つあるだけで、長い間がまるごと使えない)
    static func split(_ places: [Place], around items: [Guarded]) -> [Place] {
        let fixed = items.filter { $0.canLose <= 0 }.sorted { $0.start < $1.start }
        return places.flatMap { place -> [Place] in
            guard place.kind == .inside else { return [place] }
            let inside = fixed.filter { $0.start < place.end && $0.end > place.start }
            guard !inside.isEmpty else { return [place] }
            var result: [Place] = []
            var from = place.start
            for item in inside {
                if let part = pause(place.clip, from, item.start) { result.append(part) }
                from = max(from, item.end)
            }
            if let part = pause(place.clip, from, place.end) { result.append(part) }
            return result
        }
    }

    /// どこも聞こえないほど小さいか
    static func isSilent(_ levels: [Float]) -> Bool { loudness(levels) < silence }

    /// いちばん最後に、はっきり聞こえる音が終わる所(頭からの秒)。小さな物音(0.06 秒より短い)は数えない。無ければ nil
    static func lastSound(_ levels: [Float]) -> Double? {
        let least = 3
        guard levels.count >= least,
              let start = (0...(levels.count - least)).last(where: { start in
                  levels[start..<(start + least)].allSatisfy { $0 >= silence }
              }) else { return nil }
        return Double(start + least) * AudioAnalysis.silenceWindow
    }

    /// 話している所と比べて静かだと言える大きさ(dBFS)。これより小さい所を「間」とみなす。
    /// まわりがうるさくて、話していない所との差がはっきりしないとき・間が無いときは nil(小さな声を間と取り違えないように)
    static func quietLimit(_ levels: [Float]) -> Float? {
        let stretch = 10
        guard levels.count >= stretch else { return nil }
        // いちばん静かな 0.2 秒の中の、いちばん大きい所
        var floor = Float.greatestFiniteMagnitude
        for start in 0...(levels.count - stretch) {
            floor = min(floor, levels[start..<(start + stretch)].max() ?? floor)
        }
        let loud = loudness(levels)
        guard loud - floor >= 16 else { return nil }
        return min(max(floor + 6, silence), -30, loud - 12)
    }

    /// 終わりから数えて、音の大きさが話し声のように細かく上がり下がりしていない長さ(秒)
    static func calmTail(_ levels: [Float]) -> Double {
        // 0.1 秒ごとの大きさと、その変わり方。話し声は 1 秒に 4〜5 回、大きく上がり下がりする
        let size = 5
        let means = stride(from: 0, to: levels.count - size + 1, by: size).map { start in
            levels[start..<(start + size)].reduce(0, +) / Float(size)
        }
        let changes = zip(means, means.dropFirst()).map { abs($1 - $0) }
        let second = 10
        guard changes.count >= second else { return 0 }
        var calm = 0
        for end in stride(from: changes.count, through: second, by: -1) {
            guard changes[(end - second)..<end].reduce(0, +) / Float(second) < 1.8 else { break }
            calm = changes.count - (end - second) + 1
        }
        return Double(calm * size) * AudioAnalysis.silenceWindow
    }

    /// 大きい所(上から 5%)の大きさ
    private static func loudness(_ levels: [Float]) -> Float {
        guard !levels.isEmpty else { return -120 }
        return levels.sorted()[Int(Double(levels.count - 1) * 0.95)]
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
        guard var report = after.autoEditReport, let original = report.original.first, !cuts.isEmpty else { return after.autoEditReport }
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

extension AutoEditSettings {
    /// 長さを、自動ではなく seconds 秒にしたもの
    func lasting(_ seconds: Double) -> AutoEditSettings {
        var result = self
        result.targetDuration = seconds
        result.automaticLength = false
        result.limit(to: most)
        return result
    }

    /// ちょうどの長さを頼まれているか。おまかせの長さと、「1分以内で」のような上限だけのときは、短めでもよい
    /// (上限の少し手前を目ざすので、その長さより短く頼まれているときだけ)
    var asksExactLength: Bool {
        guard !automaticLength, targetDuration > 0 else { return false }
        return most.map { targetDuration < LengthFit.aim(under: $0) - 0.04 } ?? true
    }
}
