import Foundation

// =====================================================================
// おまかせ編集の結果の記録: 何をカットしたか・なぜか・頼んだことができたか。
//   - 作る前の作品(original)を丸ごと持ち、「カットした場面」は original といまのクリップの差から毎回求める
//     (戻した・自分で切った・元に戻した、のあとも一覧がいつも正しい)
//   - 作品と一緒に保存する(ProjectStore の ProjectFile.autoEditReport)ので、閉じて開き直しても戻せる
//   - 戻す(EditorProject.restoreCutScene)ときは、その場面の字幕・テキスト・重ねた素材と、モザイクも一緒に戻す
// =====================================================================

struct AutoEditReport: Equatable {
    /// 削った所の理由(元の作品のクリップの番号と、元素材上の秒)
    struct Reason: Codable, Equatable {
        var clip: Int
        var start: Double
        var end: Double
        var text: String
        var kind: String? = nil
    }

    /// 注文の 1 つと、できたかどうか
    struct Request: Codable, Equatable {
        enum Result: String, Codable {
            case done, partly
            case notDone = "not_done"
            /// カットでは扱えない指示(BGM・色味など)
            case notMine = "not_mine"
            /// いつもの自動: 設定として読み取った(できたかまでは確かめていない)
            case read

            /// 新しい版が書いた知らない値でも、作品ごと読めなくならないようにする
            init(from decoder: Decoder) throws {
                self = Result(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .read
            }
        }
        var request: String
        var result: Result
        var note: String
    }

    /// 作ったときの決めごと(「もう少し短く」などの直しで、同じ所から作り直すため)
    struct Recipe: Codable, Equatable {
        var settings: AutoEditSettings
        /// AI に渡した文
        var order: String
        /// 必ず残す場面(選んだ所・答えで決まった所・できあがったあとに「戻す」で戻した所)
        var keeps: [AutoEditShotHint]

        /// 自動編集が実際に削った区間。あとから人が削った区間を自動で戻さないために使う。
        /// 以前の保存形式には無いので Optional にする。
        var automaticCuts: [AutoEditShotHint]? = nil

        /// 自動編集直後のクリップ。あとから追加したクリップを自動で短縮しない。
        var editableClipIDs: [UUID]? = nil

        /// 直しを繰り返しても最初の依頼を失わないための保存用の文。
        var initialOrder: String? = nil

        /// 画面上で人が戻した場面。自動で長くした場面とは区別する。
        var restoredKeeps: [AutoEditShotHint]? = nil

        // 編集の型を使った作品だけに入る。
        // 古い作品や普通のおまかせ編集では nil。
        var patternID: UUID? = nil

        // 編集直後の比較用の値。文章・名前・素材は入れない。
        // 比較用の値だけ読めなくなってもレシピ全体を失わないよう Data にする。
        var patternStart: Data? = nil
        var retakeSpeaker: Int? = nil
        var manualBaseline: Data? = nil

        // 「流行りの作り方」で作った作品だけに入る(TrendPick)。
        // 知らない作り方が増えても記録ごと読めなくならないよう、名前は文字で持つ。
        var trend: String? = nil
        var trendTitle: String? = nil
        var trendCaptions: Bool? = nil

        /// 会話で頼まれた、明るさ・声の大きさなど(AutoEditChat.Touch.recordName。頼まれた順)。
        /// 元の動画から作り直すときに、付け直す
        var looks: [String]? = nil

        /// 会話で切ってもらった所(いちばん最初の作品 firstOriginal のクリップと秒)。長くしても・作り直しても、出さない
        var askedCuts: [AutoEditShotHint]? = nil
        /// AI が選んだ場面をもとにした動画か(そのあとに無料の直しを重ねても true)
        var fromAI: Bool? = nil

        /// できあがったときの動画の印(ProjectStore.mark)。あとから手で直したかを見分ける(HandEdits)
        var finished: Data? = nil
        /// 手で直した所を残したまま、作り直してあるか
        var hasHandEdits: Bool? = nil

        /// クリップの途中を外すと、うしろ側は新しいクリップになる。分ける前に自動で短くしてよかったものは、うしろ側も同じにする。
        /// before: 外す前にあったクリップの ID
        mutating func followSplits(in clips: [Clip], before: Set<UUID>) {
            guard var ids = editableClipIDs else { return }
            let allowed = Set(ids)
            var front: Clip? = nil
            for clip in clips {
                if before.contains(clip.id) {
                    front = clip
                } else if let front, allowed.contains(front.id), ClipOrigin.key(front) == ClipOrigin.key(clip) {
                    ids.append(clip.id)
                }
            }
            editableClipIDs = ids
        }

        var trendPick: TrendPick {
            get { TrendPick(style: TrendStyle(stored: trend), title: trendTitle ?? "", captions: trendCaptions ?? true) }
            set {
                trend = newValue.style?.rawValue
                trendTitle = newValue.style == nil || newValue.title.isEmpty ? nil : newValue.title
                trendCaptions = newValue.style == nil ? nil : newValue.captions
            }
        }
    }

    /// 切ってよいか決めきれずに残した所。結果の画面で「外す」「そのまま」を選んでもらう。
    /// 話した言葉は入れない(端末の中で読んだ言葉を、作品のファイルに残さないため)
    struct Doubt: Codable, Equatable, Identifiable {
        var id = UUID()
        /// 元の作品のクリップの番号と、切る範囲(元素材上の秒)
        var clip: Int
        var start: Double
        var end: Double
        /// SpokenTidy.Doubt.Kind の名前
        var kind: String
        /// 選んだ答え(true: 外した、false: そのまま)。まだなら nil
        var removed: Bool? = nil
        /// 人が選んだのではなく、「聞かずに外す」で外したか(作り直すときは、選んだ答えとして引き継がない)
        var isAutomatic: Bool? = nil

        /// 元の作品のクリップでの、この所
        func hint(in originals: [Clip]) -> AutoEditShotHint? {
            originals.indices.contains(clip) ? AutoEditShotHint(clipID: originals[clip].id, start: start, end: end) : nil
        }

        /// 外したときに、「カットした場面」に並べる理由
        var reason: Reason {
            Reason(clip: clip, start: start, end: end,
                   text: isAutomatic == true ? String(localized: "切るか迷った所(自動で外しました)") : String(localized: "「外す」を選んだ所"),
                   kind: "choice")
        }
    }

    /// AI が「ここが見どころ」として残した所。本当に残っているものだけを、できあがりに出す(shownMoments)
    struct Moment: Codable, Equatable {
        /// 元の作品のクリップの番号と、元素材上の秒
        var clip: Int
        var start: Double
        var end: Double
        /// 利用者に見せる一言
        var text: String
    }

    /// おまかせ編集がこの作品に足したもの。別の作り方で作り直すとき、手で付けたものと区別して、前の回の分だけを外す
    struct Additions: Codable, Equatable {
        /// アプリが選んで付けた曲のファイル名
        var song: String? = nil
        /// 仕上げた作り方(TrendStyle の名前。色と、曲の下で小さくした音は、この作り方の値と比べて見分ける)
        var style: String? = nil
        /// 最初に出した文字と、その印(VM4Baseline.mark。あとで手で直したかを見分ける)
        var opening: UUID? = nil
        var openingMark: Data? = nil
        /// 泡の音を足したか
        var bed: Bool? = nil
        /// 足した映像エフェクトと、全体にかけた粒子・四すみの暗さ(スケボー)、風の音を消したか(スノボ)
        var effects: [UUID]? = nil
        var grain: Double? = nil
        var vignette: Double? = nil
        var cleaned: Bool? = nil

        /// この回に足したもの(now)と、前の回に足してまだ残っているもの(before)を合わせる。result: できあがり
        static func merged(_ now: Additions?, _ before: Additions?, in result: ProjectSnapshot) -> Additions? {
            var all = Additions()
            // 作り方で仕上げた回は、前の回の色と文字を外してから作っている
            all.style = now?.style ?? before?.style
            all.opening = now?.opening
            all.openingMark = now?.openingMark
            // 前の回の文字がまだあれば、覚えておく(自分で直したので残した文字も。忘れると、次に文字を出すとき 2 つ重なる)
            if all.opening == nil, let id = before?.opening, result.textClips.contains(where: { $0.id == id }) {
                all.opening = id
                all.openingMark = before?.openingMark
            }
            if result.audio.bed != nil { all.bed = now?.bed ?? before?.bed }
            let shown = Set(result.videoEffects.map(\.id))
            let effects = ((before?.effects ?? []) + (now?.effects ?? [])).filter { shown.contains($0) }
            if !effects.isEmpty { all.effects = effects }
            all.grain = [now?.grain, before?.grain].compactMap { $0 }.first { $0 == result.documentary.filmGrain }
            all.vignette = [now?.vignette, before?.vignette].compactMap { $0 }.first { $0 == result.documentary.vignette }
            all.cleaned = now?.cleaned ?? before?.cleaned
            let song = result.audio.bgmURL?.lastPathComponent
            if song != nil, song == now?.song || song == before?.song { all.song = song }
            return all == Additions() ? nil : all
        }

        /// 出したままの(手で直していない)「最初の文字」。直した・消したときは nil
        func untouchedOpening(in snapshot: ProjectSnapshot) -> TextClip? {
            guard let opening, let openingMark, let item = snapshot.textClips.first(where: { $0.id == opening }),
                  VM4Baseline.mark(item) == openingMark else { return nil }
            return item
        }

        /// 会話で「最初の文字」を替えたあと: 替えた文字も、おまかせ編集で出したものとして扱う(自分で直した文字なら、そのまま)
        func followingOpening(from before: ProjectSnapshot, to after: ProjectSnapshot) -> Additions {
            guard untouchedOpening(in: before) != nil, let item = after.textClips.first(where: { $0.id == opening }) else { return self }
            var next = self
            next.openingMark = VM4Baseline.mark(item)
            return next
        }
    }

    var id = UUID()
    /// 作る前の作品(構造体の中に自分を含められないので配列で持つ)。先頭が、この回を始めたときの作品。
    /// 前の回のできあがりから続けて作ったときだけ、うしろに、いちばん最初の作品(どの回もかける前)が入る。
    /// うしろの作品には、おまかせ編集が足したもの(文字・色など)は入っていない
    var original: [ProjectSnapshot]
    var reasons: [Reason] = []
    var requests: [Request] = []
    /// できあがりのお知らせ(BGM・整理した数・使ったポイントなど)
    var notes: [String] = []
    /// AI カットで作ったか
    var usedAI = false
    /// 作品全体を作ったときだけ入る(クリップ 1 つの編集では nil。直しを頼む欄を出さない)
    var recipe: Recipe? = nil
    /// 切るか迷って残した所(前の版で作った作品には無い)
    var doubts: [Doubt]? = nil
    /// この作品に足してあるもの(前の回までの分も。前の版で作った作品には無い)
    var additions: Additions? = nil
    /// AI が残した見どころ(AI で作ったときだけ。前の版で作った作品には無い)
    var moments: [Moment]? = nil

    /// 元の作品は大きいので比較しない。
    /// 作成後に変更する記録は、履歴と保存の変更判定に含める。
    static func == (lhs: AutoEditReport, rhs: AutoEditReport) -> Bool {
        lhs.id == rhs.id
            && lhs.recipe == rhs.recipe
            && lhs.reasons == rhs.reasons
            && lhs.requests == rhs.requests
            && lhs.notes == rhs.notes
            && lhs.usedAI == rhs.usedAI
            && lhs.doubts == rhs.doubts
            && lhs.additions == rhs.additions
            && lhs.moments == rhs.moments
    }

    /// おまかせ編集を 1 度もかけていないときの作品(クリップ 1 つの編集しかしていなければ nil)
    var firstOriginal: ProjectSnapshot? { recipe != nil || original.count > 1 ? original.last : nil }

    /// 前の回の記録から、いちばん最初の作品を引きつぐ(別の作り方で、切る前から作り直せるように)。
    /// あとから足した動画があるときは、この回を始めたときの作品から、前の回までに足したもの(文字・色・曲など)を外したものを「最初」にする。
    /// 外しておかないと、そのあとに別の作り方で作り直したとき、前の回の文字や色が残って二重になる
    mutating func inheritFirst(from previous: AutoEditReport?) {
        guard let start = original.first, let previous else { return }
        var first: ProjectSnapshot
        if let before = previous.firstOriginal, TrendFinisher.canRestart(from: before, present: start.clips) {
            first = before
        } else {
            first = TrendFinisher.removing(previous.additions, from: start)
        }
        // 前の回に切った場面を隠していたモザイクも引きつぐ(この回を始めたときの作品には、もう無い)
        if let earlier = previous.original.first { first = MosaicCarry.remembering(earlier, in: first, present: start) }
        // 曲や画面の形は、作り直すときにいまのものを使う。そのほかが同じなら、1 つだけ持つ
        if TrendFinisher.restart(from: first, present: start, added: nil) != start { original = [start, first] }
    }

    /// 読み込み中に「戻す」などで変更された記録を上書きせず、
    /// 読み込みの終わった元動画だけを取り込む。
    func replacingLoadedOriginal(
        from loaded: AutoEditReport
    ) -> AutoEditReport? {
        guard id == loaded.id,
        let old = original.first,
        let fresh = loaded.original.first,
        old.clips.count == fresh.clips.count,
        old.clips.map(\.id) == fresh.clips.map(\.id) else {
            return nil
        }
        var result = self
        result.original[0] = fresh
        // 読み込んでいる間に覚えたモザイク(rememberHidden)を、無くさない
        result.original[0].textClips = old.textClips
        // いちばん最初の作品も、同じものが読めたときだけ入れ替える
        if original.count > 1, loaded.original.count == original.count, let first = original.last, let read = loaded.original.last,
           first.clips.map(\.id) == read.clips.map(\.id) {
            result.original[original.count - 1] = read
            result.original[original.count - 1].textClips = first.textClips
        }
        return result
    }

    /// 作品で使っている写真ライブラリの動画のうち、まだ読み込んでいないもの(名前 → 長さ)。
    /// 切った場面だけで使う動画は、作品を開くときには読み込まない(開くのが遅くなるため)
    static func videosToLoad(in snapshot: ProjectSnapshot) -> [String: Double] {
        var expected: [String: Double] = [:]
        for clip in snapshot.clips {
            if let name = ProjectStore.unavailablePhotoReference(for: clip.url) { expected[name] = clip.duration }
            for angle in clip.multicam.angles {
                if let name = ProjectStore.unavailablePhotoReference(for: angle.url) { expected[name] = angle.duration }
            }
        }
        for overlay in snapshot.overlays where !overlay.isImage {
            if let name = ProjectStore.unavailablePhotoReference(for: overlay.url) { expected[name] = overlay.sourceDuration }
        }
        return expected
    }

    /// まだ読み込んでいない動画を読み込んだ記録。中止した・読めなかったときは nil
    func loadingVideos(_ expected: [String: Double]) async -> AutoEditReport? {
        _ = await PhotoMediaResolver.prepareDetailed(references: Array(expected.keys), expectedDurations: expected)
        guard !Task.isCancelled, let fresh = await ProjectStore.reloaded(self), !Task.isCancelled else { return nil }
        return fresh
    }

    mutating func rememberRestoredScene(_ scene: AutoEditScene) {
        // 迷った所で「外す」を選んだあとに戻したら、「そのまま」に変えたとみなす(作り直しても外さず、もう聞かない)
        for index in (doubts ?? []).indices {
            guard let doubt = doubts?[index], doubt.removed == true, doubt.clip == scene.clipIndex,
                  doubt.start < scene.end, doubt.end > scene.start else { continue }
            doubts?[index].removed = false
            doubts?[index].isAutomatic = nil
        }
        guard var current = recipe else { return }
        let hint = AutoEditShotHint(
            clipID: scene.clipID,
            start: scene.start,
            end: scene.end
        )
        current.keeps = AutoEditScenes.merged(current.keeps + [hint])
        current.restoredKeeps = AutoEditScenes.merged(
            (current.restoredKeeps ?? []) + [hint]
        )
        // 切ってもらった所でも、自分で戻したら、もう切らない
        if let asked = current.askedCuts, let start = original.first, let first = firstOriginal {
            current.askedCuts = EditKeeps.subtracting(VM3Keep.rebase([hint], from: start, to: first), from: asked)
        }
        recipe = current
    }

    init(id: UUID = UUID(), original: ProjectSnapshot, reasons: [Reason] = [], requests: [Request] = [],
         notes: [String] = [], usedAI: Bool = false, recipe: Recipe? = nil) {
        self.id = id
        var before = original
        // 前の回の記録は持たない(回を重ねるたびに大きくならないように)
        before.autoEditReport = nil
        self.original = [before]
        self.reasons = reasons
        self.requests = requests
        self.notes = notes
        self.usedAI = usedAI
        self.recipe = recipe
    }

    /// 作る前の長さ(秒)
    var originalSeconds: Double { original.first.map { CompositionBuilder.totalDuration(for: $0) } ?? 0 }
}

/// カットした場面 1 つ
struct AutoEditCutScene: Identifiable, Equatable {
    var scene: AutoEditScene
    var reason: String
    /// おまかせ編集のあとに、自分で切った所(記録は編集の前のものなので、あとから付けたモザイクなどは戻らない)
    var isManual = false
    var id: String { scene.id }
}

extension AutoEditReport {
    /// これより短い切れ端は一覧に出さない(秒)
    static let minimumScene = 0.5

    /// いまのクリップに入っていない、元の作品の区間
    private func missingRanges(current: [Clip]) -> [(clip: Int, start: Double, end: Double)] {
        guard let before = original.first else { return [] }
        var used = [[(start: Double, end: Double)]](repeating: [], count: before.clips.count)
        for (clip, origin) in zip(current, ClipOrigin.assign(current, to: before.clips)) {
            guard let origin else { continue }
            used[origin].append((clip.startTime, clip.endTime))
            if clip.isStill { continue }
            // 分けてあったクリップを 1 つにつないだ・端をのばしたときは、はみ出した分を同じ素材のほかのクリップの所に数える
            let home = before.clips[origin]
            let extra = EditorProject.subtracting([(home.startTime, home.endTime)], from: [(clip.startTime, clip.endTime)],
                                                  minimumLength: 0.05)
            if extra.isEmpty { continue }
            for other in before.clips.indices where other != origin && ClipOrigin.key(before.clips[other]) == ClipOrigin.key(clip) {
                used[other].append(contentsOf: extra)
            }
        }
        var result: [(clip: Int, start: Double, end: Double)] = []
        for (index, clip) in before.clips.enumerated() {
            let ranges = used[index]
            if clip.isStill {
                if ranges.isEmpty { result.append((index, clip.startTime, clip.endTime)) }
                continue
            }
            for part in EditorProject.subtracting(ranges, from: [(clip.startTime, clip.endTime)],
                                                  minimumLength: Self.minimumScene) {
                result.append((index, part.start, part.end))
            }
        }
        return result
    }

    /// この場面が、いまのクリップに少しも入っていないか
    func isMissing(_ scene: AutoEditScene, current: [Clip]) -> Bool {
        missingRanges(current: current).contains {
            $0.clip == scene.clipIndex && $0.start <= scene.start + 0.01 && $0.end >= scene.end - 0.01
        }
    }

    /// カットした場面の一覧(元の並びの順)。長い所は数秒ずつに分ける
    func cutScenes(current: [Clip]) -> [AutoEditCutScene] {
        guard let before = original.first else { return [] }
        let missing = missingRanges(current: current)
        let total = missing.reduce(0) { $0 + ($1.end - $1.start) }
        let step = max(8, total / 100)
        let lines = AutoEditScenes.lines(in: before)
        var result: [AutoEditCutScene] = []
        for range in missing {
            let clip = before.clips[range.clip]
            let parts = clip.isStill ? [(start: range.start, end: range.end)]
                : AutoEditScenes.split(from: range.start, to: range.end, lines: lines[range.clip], step: step)
            for part in parts {
                let scene = AutoEditScene(clipIndex: range.clip, clipID: clip.id, start: part.start, end: part.end,
                                          text: AutoEditScenes.words(lines[range.clip], from: part.start, to: part.end))
                let known = reason(for: scene)
                result.append(AutoEditCutScene(scene: scene, reason: known ?? String(localized: "あとから自分で切った場面"),
                                               isManual: known == nil))
            }
        }
        return result
    }

    /// いちばん重なる理由。どれにも当たらなければ(作ったあとに自分で切った所)nil
    private func reason(for scene: AutoEditScene) -> String? {
        var best: (overlap: Double, text: String)? = nil
        for item in reasons where item.clip == scene.clipIndex {
            let overlap = min(item.end, scene.end) - max(item.start, scene.start)
            if overlap > scene.duration * 0.3, overlap > (best?.overlap ?? 0) { best = (overlap, item.text) }
        }
        return best?.text
    }

    /// 作った直後に呼ぶ: 理由の付いていないカットに、ふつうの理由を書いておく
    /// (あとで自分で切った所と区別するため)
    mutating func fillReasons(current: [Clip]) {
        guard let before = original.first else { return }
        let lines = AutoEditScenes.lines(in: before)
        let hasCaptions = !before.subtitles.isEmpty
        let given = reasons

        if var currentRecipe = recipe {
            if currentRecipe.automaticCuts == nil {
                let missing = missingRanges(current: current)
                let cuts: [AutoEditShotHint] = missing.compactMap { part in
                    guard before.clips.indices.contains(part.clip) else { return nil }
                    return AutoEditShotHint(
                        clipID: before.clips[part.clip].id,
                        start: part.start,
                        end: part.end
                    )
                }
                // 頼まれて切った所は、「もう少し長く」で戻さない
                currentRecipe.automaticCuts = EditKeeps.subtracting(askedCuts(in: before), from: cuts)
            }
            if currentRecipe.editableClipIDs == nil {
                currentRecipe.editableClipIDs = current.map(\.id)
            }
            if currentRecipe.initialOrder == nil {
                currentRecipe.initialOrder = currentRecipe.order
            }
            recipe = currentRecipe
        }
        for range in missingRanges(current: current) {
            let known = given.filter { $0.clip == range.clip }.map { (start: $0.start, end: $0.end) }
            for part in EditorProject.subtracting(known, from: [(range.start, range.end)], minimumLength: 0.1) {
                let talks = lines[range.clip].contains { $0.end > part.start + 0.1 && $0.start < part.end - 0.1 }
                let text: String
                if usedAI {
                    text = String(localized: "AI が選ばなかった場面")
                } else if hasCaptions && !talks {
                    text = String(localized: "話していない場面(長さに合わせてカット)")
                } else {
                    text = String(localized: "長さに合わせてカット")
                }
                let code = usedAI
                    ? "ai"
                    : (hasCaptions && !talks ? "quietLength" : "length")

                reasons.append(
                    Reason(
                        clip: range.clip,
                        start: part.start,
                        end: part.end,
                        text: text,
                        kind: code
                    )
                )
            }
        }
    }

    /// どの話を残すかを決める前に外した、言い直しの前の回・言いよどみ 1 つ
    struct DroppedTalk {
        /// 元のクリップの番号
        var clip: Int
        var drop: SpokenTidy.Drop
        /// 話し直した回(次の話)が入っている、できあがりのクリップの番号
        var piece: Int
    }

    /// 見つけた所(drops。元のクリップの ID ごと)のうち、そこだけが無くなって、次の話ができあがりに残っているもの。
    /// 長さに合わせて前後ごと外れた所や、必ず残す場面として残った所は入れない
    static func droppedTalk(_ drops: [UUID: [SpokenTidy.Drop]], originals: [Clip], built: [Clip]) -> [DroppedTalk] {
        guard !drops.isEmpty else { return [] }
        let origins = ClipOrigin.assign(built, to: originals)
        var result: [DroppedTalk] = []
        for (index, original) in originals.enumerated() {
            guard let found = drops[original.id] else { continue }
            let pieces = built.indices.filter { origins[$0] == index }
            for drop in found {
                guard let next = pieces.first(where: {
                    built[$0].startTime <= drop.after + 0.05 && built[$0].endTime >= drop.after + 0.2
                }) else { continue }
                var left = 0.0
                for piece in pieces {
                    left += max(0, min(built[piece].endTime, drop.end) - max(built[piece].startTime, drop.start))
                }
                guard left < min(0.1, (drop.end - drop.start) / 2) else { continue }
                result.append(DroppedTalk(clip: index, drop: drop, piece: next))
            }
        }
        return result
    }

    static func reasons(for dropped: [DroppedTalk]) -> [Reason] {
        dropped.map { item in
            let isRetake = item.drop.kind == .retake
            return Reason(clip: item.clip, start: item.drop.before, end: item.drop.after,
                          text: isRetake ? String(localized: "言い直しの前の回") : String(localized: "言いよどみ"),
                          kind: isRetake ? "retake" : "thinking")
        }
    }

    /// 話の整理で詰める所(組み立てたあとの作品 built の出力の秒)を、元の作品の区間と理由にする
    static func reasons(for plan: TalkCleanupPlan, built: ProjectSnapshot, originals: [Clip]) -> [Reason] {
        let layout = CompositionBuilder.timelineLayout(for: built)
        let origins = ClipOrigin.assign(built.clips, to: originals)
        var result: [Reason] = []
        for cut in plan.cuts {
            let text: String
            let code: String
            switch cut.reason {
                case .nonSpeech:
                code = "silence"
                text = String(localized: "話していない間")
                case .retake:
                code = "retake"
                text = String(localized: "言い直しの前の回")
                case .thinking:
                code = "thinking"
                text = String(localized: "言いよどみ")
                case .lookup:
                code = "lookup"
                text = String(localized: "調べ物をしている所")
                case .chosen:
                code = "choice"
                text = String(localized: "「外す」を選んだ所")
            }
            for (index, clip) in built.clips.enumerated() where index < layout.count {
                let place = layout[index]
                let from = max(cut.start, place.start)
                let to = min(cut.end, place.end)
                guard to - from > 0.05, let origin = origins[index] else { continue }
                let a = clip.shownSourceTime(atOutputOffset: from - place.start)
                let b = clip.shownSourceTime(atOutputOffset: to - place.start)
                result.append(Reason(clip: origin, start: min(a, b), end: max(a, b), text: text, kind: code))
            }
        }
        return result
    }
}

// MARK: - 会話で切ってもらった所

extension AutoEditReport {
    /// AI が選んだ場面をもとにした動画か
    var isFromAI: Bool { usedAI || recipe?.fromAI == true }

    /// 会話で切ってもらった所 cuts(place のクリップと秒)を覚える。shown: 切ったあとのクリップ。
    /// 始まりの見せ場などで同じ場面を 2 回使っていて、まだ映っている所は、切ったことにしない
    mutating func rememberAskedCuts(_ cuts: [AutoEditShotHint], in place: ProjectSnapshot, shown: [Clip]) {
        guard recipe != nil, !cuts.isEmpty, let first = firstOriginal else { return }
        let found = EditKeeps.unseen(VM3Keep.rebase(cuts, from: place, to: first), originals: first.clips, in: shown)
        guard !found.isEmpty else { return }
        let known = recipe?.askedCuts ?? []
        recipe?.askedCuts = AutoEditScenes.merged(known + found)
    }

    /// 会話で切ってもらった所(target のクリップと秒)
    func askedCuts(in target: ProjectSnapshot) -> [AutoEditShotHint] {
        guard let cuts = recipe?.askedCuts, !cuts.isEmpty, let first = firstOriginal else { return [] }
        return VM3Keep.rebase(cuts, from: first, to: target)
    }
}

// MARK: - 切るか迷って残した所

extension AutoEditReport {
    /// 迷った所(できあがり built の出力の秒)を、元の作品のクリップと元素材の秒にする。元のクリップをまたぐ所は聞かない
    static func doubts(_ found: [SpokenCheck.Doubt], built: ProjectSnapshot, originals: [Clip]) -> [Doubt] {
        guard !found.isEmpty else { return [] }
        let layout = CompositionBuilder.timelineLayout(for: built)
        let origins = ClipOrigin.assign(built.clips, to: originals)
        var result: [Doubt] = []
        for item in found {
            let inside = built.clips.indices.filter { index in
                index < layout.count && min(layout[index].end, item.end) - max(layout[index].start, item.start) > 0.01
            }
            guard let first = inside.first, let last = inside.last, let origin = origins[first],
                  inside.allSatisfy({ origins[$0] == origin }) else { continue }
            let start = built.clips[first].sourceTime(atOutputOffset: max(0, item.start - layout[first].start))
            let end = built.clips[last].sourceTime(atOutputOffset: min(item.end, layout[last].end) - layout[last].start)
            // 頭の見せ場などで同じ場面を 2 回使っていても、聞くのは 1 回だけ
            guard end - start >= 0.5, !result.contains(where: { $0.clip == origin && $0.start < end && $0.end > start }) else { continue }
            result.append(Doubt(clip: origin, start: start, end: end, kind: item.kind.rawValue))
        }
        return result
    }

    /// 前の回(previous)に選んだ答え。作り直しても、また聞かずにそのとおりにする。番号は、今回の元の作品 originals に合わせる
    static func answeredDoubts(_ previous: AutoEditReport?, originals: [Clip]) -> [Doubt] {
        guard let before = previous?.original.first?.clips else { return [] }
        return (previous?.doubts ?? []).compactMap { doubt in
            guard doubt.removed != nil, doubt.isAutomatic != true, before.indices.contains(doubt.clip) else { return nil }
            let key = ClipOrigin.key(before[doubt.clip])
            if originals.indices.contains(doubt.clip), ClipOrigin.key(originals[doubt.clip]) == key { return doubt }
            guard let index = originals.firstIndex(where: {
                ClipOrigin.key($0) == key && $0.startTime < doubt.end && $0.endTime > doubt.start
            }) else { return nil }
            var moved = doubt
            moved.clip = index
            return moved
        }
    }

    /// 迷った所が、いまの作品のどこ(出力の秒)にあるか。もう無ければ nil。
    /// 同じ場面を頭の見せ場などでも使っているときは、長い方だけ
    func place(of doubt: Doubt, in snapshot: ProjectSnapshot) -> (start: Double, end: Double)? {
        original.first.flatMap { Self.place(of: doubt, originals: $0.clips, in: snapshot) }
    }

    static func place(of doubt: Doubt, originals: [Clip], in snapshot: ProjectSnapshot) -> (start: Double, end: Double)? {
        guard let hint = doubt.hint(in: originals) else { return nil }
        var groups: [(start: Double, end: Double)] = []
        for range in AutoEditScenes.outputRanges(of: [hint], originals: originals, in: snapshot) {
            if let last = groups.last, abs(range.start - last.end) < 0.05 {
                groups[groups.count - 1].end = max(last.end, range.end)
            } else {
                groups.append(range)
            }
        }
        guard let longest = groups.max(by: { $0.end - $0.start < $1.end - $1.start }), longest.end - longest.start >= 0.8 else { return nil }
        return longest
    }

    /// まだ選んでいない所と、いまの場所(始まりの順)
    func openDoubts(in snapshot: ProjectSnapshot) -> [(doubt: Doubt, start: Double, end: Double)] {
        (doubts ?? []).filter { $0.removed == nil }.compactMap { doubt in
            place(of: doubt, in: snapshot).map { (doubt: doubt, start: $0.start, end: $0.end) }
        }.sorted { $0.start < $1.start }
    }
}

// MARK: - 残した見どころ

extension AutoEditReport {
    /// いまの動画に残っている見どころ(できあがりの順)。あとで切った所・半分も残っていない所は出さない
    func shownMoments(in current: ProjectSnapshot) -> [AutoEditShownMoment] {
        guard let before = original.first, let moments, !moments.isEmpty else { return [] }
        let layout = CompositionBuilder.timelineLayout(for: current)
        var result: [AutoEditShownMoment] = []
        for (number, moment) in moments.enumerated() where before.clips.indices.contains(moment.clip) && moment.end > moment.start {
            let source = before.clips[moment.clip]
            let key = ClipOrigin.key(source)
            var shown: [(start: Double, end: Double)] = []
            // 映っている所(間を詰めて分かれただけの続きは、1 つと数える)
            var places: [(length: Double, time: Double, clip: Int, end: Double)] = []
            for (index, clip) in current.clips.enumerated() where index < layout.count && ClipOrigin.key(clip) == key {
                if source.isStill {
                    shown = [(moment.start, moment.end)]
                    places.append((0, layout[index].start, index, 0))
                    continue
                }
                let from = max(moment.start, clip.startTime)
                let to = min(moment.end, clip.endTime)
                guard to > from else { continue }
                shown.append((from, to))
                if let last = places.last, last.clip == index - 1, from >= last.end - 0.05, from - last.end < 3 {
                    places[places.count - 1] = (last.length + to - from, last.time, index, to)
                } else {
                    places.append((to - from, layout[index].start + clip.shownOutputRange(from: from, to: to).start, index, to))
                }
            }
            // いちばん長く映っている所。出だしに見せ場を先に出している動画では、あとの(話の流れの中の)方
            var best: (length: Double, time: Double, clip: Int, end: Double)? = nil
            for place in places where place.length >= (best?.length ?? 0) - 0.05 { best = place }
            let lost = EditorProject.subtracting(shown, from: [(moment.start, moment.end)], minimumLength: 0)
                .reduce(0) { $0 + $1.end - $1.start }
            guard let best, lost <= (moment.end - moment.start) * 0.5, !result.contains(where: { $0.text == moment.text }) else { continue }
            result.append(AutoEditShownMoment(id: number, text: moment.text, time: best.time))
        }
        return result.sorted { $0.time < $1.time }
    }

    /// 無料の直しで作り直したとき: 前に AI が残した見どころを、この回の作品の番号に直して引きつぐ
    mutating func inheritMoments(from previous: AutoEditReport?) {
        guard let previous, let old = previous.moments, let from = previous.original.first, let to = original.first else { return }
        let moved: [Moment] = old.compactMap { item in
            guard from.clips.indices.contains(item.clip) else { return nil }
            let hint = AutoEditShotHint(clipID: from.clips[item.clip].id, start: item.start, end: item.end)
            // 途中を詰めてあって 2 つ以上に分かれているときは、いちばん長い所
            guard let part = VM3Keep.rebase([hint], from: from, to: to).max(by: { $0.end - $0.start < $1.end - $1.start }),
                  let index = to.clips.firstIndex(where: { $0.id == part.clipID }) else { return nil }
            return Moment(clip: index, start: part.start, end: part.end, text: item.text)
        }
        moments = moved.isEmpty ? nil : moved
    }
}

extension EditorProject {
    /// 迷って残した所を外す。外した所は「カットした場面」に並び、あとから戻せる。呼ぶ前に history.record すること。
    /// 返すのは、つなぎ目(出力の秒)と短くなった秒
    @discardableResult
    func removeDoubt(_ doubt: AutoEditReport.Doubt) -> (time: Double, seconds: Double)? {
        guard var report = autoEditReport, let index = report.doubts?.firstIndex(where: { $0.id == doubt.id }),
              let place = report.place(of: doubt, in: snapshot()) else { return nil }
        let known = Set(clips.map(\.id))
        let seconds = removeOutputRanges([place])
        guard seconds > 0.05 else { return nil }
        report.original = autoEditReport?.original ?? report.original
        report.recipe?.followSplits(in: clips, before: known)
        report.doubts?[index].removed = true
        report.reasons.append(doubt.reason)
        autoEditReport = report
        return (place.start, seconds)
    }

    /// 迷った所 found を、聞かずに外す(DoubtTaste.remove)。外せたものを removed にして返す(外せなかったものは、いつもどおり聞く)
    func removeDoubts(_ found: [AutoEditReport.Doubt], originals: [Clip]) -> [AutoEditReport.Doubt] {
        found.map { doubt in
            var answered = doubt
            if let place = AutoEditReport.place(of: doubt, originals: originals, in: snapshot()),
               removeOutputRanges([place]) > 0.05 {
                answered.removed = true
                answered.isAutomatic = true
            }
            return answered
        }
    }

    /// 迷って残した所を、そのままにする(もう聞かない)
    func keepDoubt(_ doubt: AutoEditReport.Doubt) {
        guard let index = autoEditReport?.doubts?.firstIndex(where: { $0.id == doubt.id }) else { return }
        autoEditReport?.doubts?[index].removed = false
    }
}

extension TalkCleanupPlan {
    /// ranges(出力の秒。必ず残す場面)に入る所は詰めない
    mutating func protect(_ ranges: [(start: Double, end: Double)]) {
        guard !ranges.isEmpty else { return }
        cuts = cuts.flatMap { cut -> [Cut] in
            // 重ならない所は、短い詰め(言いよどみなど)もそのままにする
            guard ranges.contains(where: { $0.start < cut.end && $0.end > cut.start }) else { return [cut] }
            // 話した言葉から見つけた言い直しは、残す場面に少しでもかかれば、まるごと残す(言葉の途中で切らない)
            if cut.spoken { return [] }
            return EditorProject.subtracting(ranges, from: [(cut.start, cut.end)], minimumLength: TalkCleanup.minimumGap).map { part in
                var kept = cut
                kept.start = part.start
                kept.end = part.end
                return kept
            }
        }
    }
}

// MARK: - カットした場面を戻す

extension EditorProject {
    /// カットした場面 1 つを、元の並びの場所に入れ直す。その場面にあった字幕・テキスト・重ねた素材・音と、モザイクも戻す。
    /// 戻した場所(出力の秒)を返す。呼ぶ前に history.record すること
    @discardableResult
    func restoreCutScene(_ scene: AutoEditScene, from report: AutoEditReport) -> Double? {
        guard var before = report.original.first, before.clips.indices.contains(scene.clipIndex) else { return nil }
        let source = before.clips[scene.clipIndex]
        let start = max(source.startTime, scene.start)
        let end = min(source.endTime, scene.end)
        guard end - start > 0.05 else { return nil }

        // 1) 戻すクリップ
        var clip = source.duplicated()
        let cutHead = start > source.startTime + 0.01
        let cutTail = end < source.endTime - 0.01
        if cutHead || cutTail {
            clip.restrictToSource(start, end, of: source)
            // 逆再生では、元素材の終わりのほうが先に映る
            clip.clearCutEdges(head: source.showsReversed ? cutTail : cutHead, tail: source.showsReversed ? cutHead : cutTail)
        }
        clip.startTime = start
        clip.endTime = end
        clip.transition = ClipTransition()
        // 色味は、いま残っている同じ素材に合わせる(おまかせ編集で付けた色が、戻した所だけ無いと目立つ)
        let key = ClipOrigin.key(source)
        if let sibling = clips.first(where: { ClipOrigin.key($0) == key }) {
            clip.filter = sibling.filter
            // BGM に合わせて下げた音量も合わせる(戻した所だけ音が大きくならないように)
            let loudest = clips.filter { ClipOrigin.key($0) == key }.map(\.audio).max { $0.volume < $1.volume }
            // 話している場面は、静かな場面に合わせて小さくしない(声が聞こえなくなるため)
            if let loudest, loudest.volume < clip.audio.volume, scene.text.isEmpty {
                let own = clip.audio.ownVolume ?? clip.audio.volume
                clip.audio.volume = loudest.volume
                // 次に作り直すとき、もう一度小さくしないように
                if loudest.ownVolume != nil { clip.audio.ownVolume = own }
            }
        } else if let common = clips.first?.filter, clips.allSatisfy({ $0.filter == common }) {
            clip.filter = common
        }

        // 2) 入れる場所
        let items = ScenePlacement.items(clips, originals: before.clips)
        let order = source.showsReversed ? -end : start
        let index = min(ScenePlacement.insertionIndex(items, clip: scene.clipIndex, start: order), clips.count)
        // 元の作品で、この場面が映っていた時間(出力の秒)
        let oldPlaces = CompositionBuilder.timelineLayout(for: before)
        guard scene.clipIndex < oldPlaces.count else { return nil }
        let shown = source.shownOutputRange(from: start, to: end)
        let shownFrom = oldPlaces[scene.clipIndex].start + shown.start
        let shownTo = oldPlaces[scene.clipIndex].start + shown.end
        // おまかせ編集のあとに付けたモザイクとスタンプも、元の作品にあったものと同じに扱う(切れ目まで隠した顔が、戻した場面で映らないように)
        let route = FootageRoute(from: snapshot(), to: before, hold: max(1, shownTo - shownFrom))
        let known = Set(before.textClips.filter { route.following($0) == [$0] }.map(\.id))
        /// あとから付けた・出し方を変えたスタンプ(元の作品での長さが分からない)
        let loose = Set(textClips.filter { $0.isSticker && !known.contains($0.id) }.map(\.id))
        before.textClips = before.textClips.flatMap(route.following)
        before.textClips += route.hidden(beside: before.textClips)
        let oldLayout = CompositionBuilder.timelineLayout(for: snapshot())
        let oldEnd = oldLayout.last?.end ?? 0
        let edge = index > 0 && index - 1 < oldLayout.count ? oldLayout[index - 1].end : 0
        let nextStart: Double? = index < oldLayout.count ? oldLayout[index].start : nil

        // 切れ目をまたいだまま残る、重ねた動画。その上のモザイクは動画の絵に付いているので、分けずに残す
        // (動きを付けた動画は切れ目で分けるので、入れない)。動画が伸びて出てくる続きの絵は、下の 4) で隠す
        let latestStart: Double = min(edge, nextStart ?? edge) - 0.001
        var spanning: [UUID] = []
        for item in overlays where !item.isImage && item.keyframes.isEmpty {
            guard item.start < latestStart, item.end > edge + 0.001,
                  let old = before.overlays.first(where: { $0.id == item.id }),
                  old.url == item.url, abs(old.speed - item.speed) < 0.001 else { continue }
            spanning.append(item.id)
        }
        let staying = Set(mosaicsOnOverlays().filter { spanning.contains($0.overlay.id) }.map { $0.item.id })
        // 切れ目をまたぐモザイクは、先に 2 つに分けておく(後ろの映像がずれた分だけ、隠せない所ができないように)
        splitMosaics(at: edge, nextStart: nextStart, except: staying)
        // 次のクリップと重なっている間だけのモザイクは、その場にも残し、ずれる次のクリップにも付ける(あとで length だけずらす)
        var overlapped: [TextClip] = []
        if let nextStart, nextStart < edge - 0.001 {
            for item in textClips where item.isMosaic && item.end > nextStart + 0.001 && item.end <= edge + 0.001 {
                let from = max(item.start, nextStart)
                var copy = item.mosaicSlice(from: from, to: item.end, newStart: from, newEnd: item.end) { $0 }
                copy.id = UUID()
                overlapped.append(copy)
            }
        }

        if index > 0, clips[index - 1].transition.isActive, clips[index - 1].transition.keepsContent {
            let effects = ScenePlacement.effects(in: clips, adding: clip, at: index)
            clips[index - 1].transition = effects.previous
            clip.transition = effects.added
        } else if index > 0 {
            // 前の切れ端から続いているなら、つなぎの効果は戻した場面の後ろへ移す
            let previous = clips[index - 1]
            let gap = source.showsReversed ? previous.startTime - end : previous.endTime - start
            if ClipOrigin.key(previous) == key, abs(gap) < 0.05 {
                clip.transition = previous.transition
                clips[index - 1].transition = ClipTransition()
            }
        }
        clips.insert(clip, at: index)
        // まだ切ったままの所に、隠してあった顔などがあれば、効果の間に見えないようにする
        MosaicCarry.removeRevealingEffects(from: &clips, known: [before] + report.original.dropFirst(), joins: [index - 1, index])
        let newLayout = CompositionBuilder.timelineLayout(for: snapshot())
        guard index < newLayout.count else { return nil }
        let placed = newLayout[index]
        let length = (newLayout.last?.end ?? oldEnd) - oldEnd

        // 3) 後ろの部品をずらす。最初のタイトルは頭に残し、終わりまで出していた文字(PR 表示など)は終わりまで延ばす
        let opening = Set(titleCards.filter { index == 0 && $0.start < 0.05 }.map(\.id))
        let fullLength = Set(textClips.filter { !$0.isMosaic && $0.start < edge - 0.05 && $0.end >= oldEnd - 0.1 }.map(\.id))
        let openingText = Set(textClips.filter { index == 0 && !$0.isMosaic && $0.start < 0.05 && $0.end >= oldEnd - 0.1 }.map(\.id))
        // おまかせ編集が出した「最初の文字」は、先頭に場面を戻しても最初に出す(自分で動かしてあれば、ほかの文字と同じにずらす)
        let title = report.additions?.opening
        let titleStart = index == 0 ? textClips.first { $0.id == title && abs($0.start - TrendStyle.openingStart) < 0.05 }?.start : nil
        // 切れ目をまたいでいる文字・重ねた素材は、元の作品でもこの場面の前後に続いていたなら、戻した分だけのばす
        // (編集で短くなった分まで。長さが変わっていないもの・次のクリップの頭から始まって一緒にずれるものは触らない)
        let spanLimit = min(edge, nextStart ?? edge) - 0.05
        for i in textClips.indices {
            let item = textClips[i]
            guard !item.isMosaic, !fullLength.contains(item.id), item.start < spanLimit, item.end > edge + 0.05 else { continue }
            var growth = length
            // 元の作品での長さが分からないスタンプは、戻した分だけのばす(後ろの場面で隠していた顔が、見えないように)
            if !loose.contains(item.id) {
                guard let old = before.textClips.first(where: { $0.id == item.id && $0.start < shownFrom + 0.05 && $0.end > shownTo + 0.05 }),
                      old.duration - item.duration > 0.05 else { continue }
                growth = min(length, old.duration - item.duration)
            }
            if item.keyframes.isEmpty {
                textClips[i].duration += growth
            } else {
                // 動きが付いているものは切れ目で 2 つに分ける(後ろの動きが、後ろの映像に付いたままになるように)
                var tail = item
                tail.id = UUID()
                tail.start = edge
                tail.duration = item.end - edge
                tail.keyframes = KeyframeInterpolator.shifted(item.keyframes, removingHead: edge - item.start)
                textClips[i].duration = edge - item.start
                textClips.append(tail)
            }
        }
        for i in overlays.indices {
            let item = overlays[i]
            guard item.start < spanLimit, item.end > edge + 0.05,
                  let old = before.overlays.first(where: { $0.id == item.id && $0.start < shownFrom + 0.05 && $0.end > shownTo + 0.05 }),
                  old.duration - item.duration > 0.05 else { continue }
            if item.keyframes.isEmpty {
                // 動画は、元の作品で使っていた終わりより先の映像を出さない
                let room = item.isImage ? Double.greatestFiniteMagnitude
                                        : old.sourceStart / max(item.speed, 0.01) + old.duration - item.sourceStart / max(item.speed, 0.01)
                let grown = item.duration + min(length, old.duration - item.duration)
                overlays[i].duration = max(item.duration, min(grown, room))
            } else {
                var tail = item
                tail.id = UUID()
                tail.start = edge
                tail.duration = item.end - edge
                if !item.isImage { tail.sourceStart = item.sourceStart + (edge - item.start + length) * item.speed }
                tail.keyframes = KeyframeInterpolator.shifted(item.keyframes, removingHead: edge - item.start)
                if !item.isImage {
                    tail.duration = min(tail.duration, max(0.1, (item.sourceDuration - tail.sourceStart) / max(item.speed, 0.01)))
                }
                overlays[i].duration = edge - item.start
                overlays.append(tail)
            }
        }
        insertTimelineGap(at: edge, length: length, overlapStart: nextStart, splitsMosaics: false)
        textClips.append(contentsOf: overlapped.map { item in
            var moved = item
            moved.start += length
            return moved
        })
        for i in titleCards.indices where opening.contains(titleCards[i].id) { titleCards[i].start = 0 }
        if let titleStart, let i = textClips.firstIndex(where: { $0.id == title }) { textClips[i].start = titleStart }
        let newEnd = newLayout.last?.end ?? oldEnd
        for i in textClips.indices {
            if openingText.contains(textClips[i].id) { textClips[i].start = 0 }
            if fullLength.contains(textClips[i].id) || openingText.contains(textClips[i].id) {
                textClips[i].duration = max(textClips[i].duration, newEnd - textClips[i].start)
            }
        }

        // 4) その場面にあった部品を戻す
        for id in spanning { coverOverlay(id, from: edge, as: before) }
        restoreItems(of: before, from: shownFrom, to: shownTo, at: index,
                     newStart: placed.start, newEnd: placed.end, title: title)
        return placed.start
    }

    /// 元の作品の old〜oldEnd にあった部品を、newStart から置き直す(戻した場面は clips[index])。まだ残っている部品(同じ id)は二重に入れない。
    /// title: おまかせ編集が出した「最初の文字」(1 つだけ出すので、残っていれば何もしない)
    private func restoreItems(of before: ProjectSnapshot, from old: Double, to oldEnd: Double, at index: Int,
                              newStart: Double, newEnd: Double, title: UUID?) {
        let shift = newStart - old
        func overlap(_ start: Double, _ end: Double) -> (from: Double, to: Double)? {
            let from = max(start, old)
            let to = min(end, oldEnd)
            return to > from ? (from, to) : nil
        }
        /// いまある部品が、time までつながっているか(またいでいるときも)
        func touches(_ start: Double, _ end: Double, _ time: Double) -> Bool { start <= time + 0.05 && end >= time - 0.15 }
        func startsHere(_ start: Double) -> Bool { start >= old - 0.01 && start < oldEnd - 0.01 }
        func place(_ time: Double) -> Double { min(max(time + shift, newStart), newEnd) }

        // 字幕
        let spoken = before.subtitles.filter { cue in overlap(cue.start, cue.end).map { $0.to - $0.from >= 0.15 } ?? false }
        let footage = spoken.isEmpty ? nil : CaptionFootage(before, in: snapshot())
        for cue in spoken {
            // 前に戻した場面と続いていれば、そこも合わせて考える
            guard let (parts, added) = footage?.shown(cue, around: index, beside: subtitles.filter { $0.id != cue.id }),
                  let first = parts.first, let last = parts.last, last.end - first.start > 0.05 else { continue }
            if let left = subtitles.firstIndex(where: { $0.id == cue.id && $0.start < last.end + 0.15 && $0.end > first.start - 0.15 }) {
                // 途中で切られていた字幕は、つながるならのばす
                subtitles[left] = CutCaption.completed(subtitles[left], with: cue, parts: parts, added: added)
                continue
            }
            // 途中から・途中までのときは、そこで話している言葉だけにする(前は、話していない言葉まで出た)
            guard var moved = CutCaption.part(of: cue, in: parts) else { continue }
            let isElsewhere = subtitles.contains { $0.id == cue.id }
            // 言葉の時刻が分からない字幕は、半分以上が映るときだけ
            if isElsewhere || !moved.cutTimed {
                guard parts.reduce(0.0, { $0 + $1.to - $1.from }) >= cue.duration * 0.5 else { continue }
            }
            if isElsewhere { moved.id = UUID() }
            subtitles.append(moved)
        }

        // モザイク: 一部でも重なれば必ず戻す(隠していた顔が、戻した場面で映らないように)
        for item in MosaicRemap.remapped(before.textClips, from: before, to: snapshot()) where item.isMosaic {
            guard let part = overlap(item.start, item.end) else { continue }
            let from = part.from <= old + 0.02 ? newStart : place(part.from)
            let to = part.to >= oldEnd - 0.02 ? newEnd : place(part.to)
            guard to > from else { continue }
            var slice = item.mosaicSlice(from: part.from, to: part.to, newStart: from, newEnd: to) { place($0) }
            slice.id = UUID()
            textClips.append(slice)
        }
        // テキスト・ステッカー
        for item in before.textClips where !item.isMosaic {
            guard let part = overlap(item.start, item.end), part.to - part.from >= 0.2 else { continue }
            var moved = item
            moved.start = place(part.from)
            moved.duration = place(part.to) - moved.start
            if let i = textClips.firstIndex(where: { $0.id == item.id }) {
                if item.id == title { continue }
                // 切れ目で短くなっていた文字は、つながるならのばす。離れているなら、この場面の分だけ別に入れる
                if touches(textClips[i].start, textClips[i].end, moved.start), item.keyframes.isEmpty || textClips[i].end >= moved.end - 0.05 {
                    textClips[i].duration = max(textClips[i].duration, moved.end - textClips[i].start)
                    continue
                }
                // この場面のすぐ後ろから出ているスタンプは、前へのばす
                if item.isSticker, item.keyframes.isEmpty, textClips[i].keyframes.isEmpty, abs(textClips[i].start - moved.end) < 0.15 {
                    textClips[i] = textClips[i].timed(from: moved.start, to: textClips[i].end)
                    continue
                }
                moved.id = UUID()
            }
            moved.keyframes = KeyframeInterpolator.shifted(item.keyframes, removingHead: part.from - item.start)
            textClips.append(moved)
        }
        // 重ねた素材
        for item in before.overlays {
            guard let part = overlap(item.start, item.end), part.to - part.from >= 0.3 else { continue }
            let head = part.from - item.start
            var moved = item
            moved.start = place(part.from)
            moved.duration = place(part.to) - moved.start
            if !item.isImage { moved.sourceStart = item.sourceStart + head * item.speed }
            if let i = overlays.firstIndex(where: { $0.id == item.id }) {
                let existing = overlays[i]
                let continues = item.isImage
                    || abs(existing.sourceStart + (moved.start - existing.start) * existing.speed - moved.sourceStart) < 0.15
                if touches(existing.start, existing.end, moved.start), continues,
                   item.keyframes.isEmpty || existing.end >= moved.end - 0.05 {
                    overlays[i].duration = max(existing.duration, moved.end - existing.start)
                    continue
                }
                moved.id = UUID()
            }
            moved.keyframes = KeyframeInterpolator.shifted(item.keyframes, removingHead: head)
            overlays.append(moved)
        }
        // 映像から切り離した音声は、この場面の分を必ず入れる(クリップの音は消してあるので、無いと無音になる)
        for item in before.narration where item.track != nil {
            guard let part = overlap(item.start, item.end), part.to - part.from >= 0.05 else { continue }
            var moved = item
            moved.start = place(part.from)
            moved.duration = place(part.to) - moved.start
            moved.sourceStart = item.sourceStart + part.from - item.start
            if part.from > item.start + 0.01 { moved.fadeIn = 0 }
            if part.to < item.end - 0.01 { moved.fadeOut = 0 }
            let covered = narration.contains { other in
                other.url == item.url && other.start <= moved.start + 0.05 && other.end >= moved.end - 0.05
                    && abs(other.sourceStart + moved.start - other.start - moved.sourceStart) < 0.1
            }
            if covered || moved.duration <= 0.05 { continue }
            if narration.contains(where: { $0.id == item.id }) { moved.id = UUID() }
            narration.append(moved)
        }
        // 始まりがこの場面にあった部品
        let narrationIDs = Set(narration.map(\.id))
        narration.append(contentsOf: before.narration.filter { $0.track == nil && startsHere($0.start) && !narrationIDs.contains($0.id) }.map { item in
            var moved = item
            moved.start = place(item.start)
            return moved
        })
        let cardIDs = Set(titleCards.map(\.id))
        titleCards.append(contentsOf: before.titleCards.filter { startsHere($0.start) && !cardIDs.contains($0.id) }.map { item in
            var moved = item
            moved.start = place(item.start)
            return moved
        })
        let telopIDs = Set(lowerThirds.map(\.id))
        lowerThirds.append(contentsOf: before.lowerThirds.filter { startsHere($0.start) && !telopIDs.contains($0.id) }.map { item in
            var moved = item
            moved.start = place(item.start)
            return moved
        })
        let drawingIDs = Set(drawings.map(\.id))
        drawings.append(contentsOf: before.drawings.filter { startsHere($0.start) && !drawingIDs.contains($0.id) }.map { item in
            var moved = item
            moved.start = place(item.start)
            return moved
        })
        let effectIDs = Set(videoEffects.map(\.id))
        videoEffects.append(contentsOf: before.videoEffects.filter { startsHere($0.start) && !effectIDs.contains($0.id) }.map { item in
            var moved = item
            moved.start = place(item.start)
            return moved
        })
        let markerIDs = Set(markers.map(\.id))
        markers.append(contentsOf: before.markers.filter { startsHere($0.time) && !$0.fromBGM && !markerIDs.contains($0.id) }.map { item in
            var moved = item
            moved.time = place(item.time)
            return moved
        })
        sortSubtitles()
        sortTextClips()
        sortOverlays()
        sortNarration()
        sortMarkers()
        titleCards.sort { $0.start < $1.start }
        lowerThirds.sort { $0.start < $1.start }
    }
}
