import Foundation

/// できあがった作品に直接行う、ポイントを使わない手直し。
/// クラウドAI、端末内AI、課金処理は呼ばない。
enum AutoEditQuickEditor {
    typealias Range = (start: Double, end: Double)

    struct Result {
        var snapshot: ProjectSnapshot
        var seekTime: Double
        var message: String
    }

    struct Candidate {
        var clipIndex: Int
        var originalIndex: Int
        var start: Double
        var end: Double

        var duration: Double {
            max(0, end - start)
        }
    }

    private static let minimumCut = 0.5
    private static let edgeMargin = 0.35
    private static let itemMargin = 0.12
    private static let minimumResult = 3.0

    static func unavailableMessage(
        for change: AutoEditTalk.QuickChange
    ) -> String {
        switch change {
            case .shorter:
            return String(localized: "話や手直しを残したまま、これ以上短くできません。")
            case .longer:
            return String(localized: "これ以上戻せる場面がありません。")
            case .faster:
            return String(localized: "これ以上、話の間を安全に詰められません。")
            case .slower:
            return String(localized: "これ以上、場面に余裕を持たせられません。")
        }
    }

    /// 解析に時間がかかる場合も、呼び出し側の作品には触れない。
    /// seconds: 長くする・短くする秒数(「1 分にして」と頼まれたとき。nil なら少しだけ)。
    /// isLimit: 長くするとき、その秒数を少しも超えない(「1分以内で、もっと長く」)
    static func make(
        change: AutoEditTalk.QuickChange,
        snapshot: ProjectSnapshot,
        seconds: Double? = nil,
        isLimit: Bool = false
    ) async throws -> Result? {
        try Task.checkCancellation()

        guard let report = snapshot.autoEditReport,
        let recipe = report.recipe,
        let original = report.original.first,
        !snapshot.clips.isEmpty else {
            return nil
        }

        if change == .shorter, let seconds {
            return try await shorten(snapshot, by: seconds, original: original, recipe: recipe)
        }

        switch change {
            case .shorter, .faster:
            let candidates = try await shorteningCandidates(
                snapshot: snapshot,
                original: original,
                recipe: recipe,
                change: change
            )
            try Task.checkCancellation()
            return shorten(
                snapshot: snapshot,
                candidates: candidates,
                change: change
            )

            case .longer, .slower:
            return try await expand(
                snapshot: snapshot,
                change: change,
                seconds: seconds,
                isLimit: isLimit
            )
        }
    }

    /// ちょうど seconds 秒短くする。静かな所を詰めるだけで届くときだけ(場面は減らさない)
    private static func shorten(
        _ snapshot: ProjectSnapshot,
        by seconds: Double,
        original: ProjectSnapshot,
        recipe: AutoEditReport.Recipe
    ) async throws -> Result? {
        let length = CompositionBuilder.playbackDuration(for: snapshot)
        guard length - seconds >= minimumResult,
        case .done(let made) = try await LengthFit.fitProject(snapshot, to: length - seconds),
        !made.cuts.isEmpty else {
            return nil
        }
        let message = String(localized: "約 \(max(1, Int(made.removed.rounded()))) 秒短くしました(ポイントは使っていません)。")
        var result = made.snapshot
        // このあとの直しで、元の長さに戻らないように
        let reached = CompositionBuilder.totalDuration(for: result)
        result.autoEditReport?.recipe?.settings.targetDuration = reached
        result.autoEditReport?.recipe?.settings.automaticLength = false
        result.autoEditReport?.notes = [message]
        result.autoEditReport?.requests = AutoEditFreeVerification.quickResult(
            original: original,
            before: snapshot,
            after: made.snapshot,
            recipe: recipe,
            change: .shorter
        )
        return Result(snapshot: result, seekTime: max(0, made.cuts[0].start - 0.5), message: message)
    }

    /// 手で置いた項目は、短縮の対象から除外する。
    /// モザイクを含む文字も、時間をまたいで切らない。
    static func protectedRanges(
        snapshot: ProjectSnapshot,
        original: ProjectSnapshot,
        recipe: AutoEditReport.Recipe
    ) -> [Range] {
        let sponsor = SponsorCheck.mustSayKeeps(
            snapshot.sponsorBrief,
            snapshot: original
        )
        let keeps = AutoEditScenes.merged(
            recipe.keeps + (recipe.restoredKeeps ?? []) + sponsor
        )
        var result = AutoEditScenes.outputRanges(
            of: keeps,
            originals: original.clips,
            in: snapshot
        )

        func protect(_ start: Double, _ end: Double) {
            guard start.isFinite, end.isFinite, end > start else { return }
            result.append((
                    start: max(0, start - itemMargin),
                    end: end + itemMargin
                ))
        }

        for item in snapshot.subtitles {
            protect(item.start, item.end)
        }
        for item in snapshot.textClips {
            protect(item.start, item.end)
        }
        for item in snapshot.overlays {
            protect(item.start, item.end)
        }
        for item in snapshot.narration {
            protect(item.start, item.end)
        }
        for item in snapshot.titleCards {
            protect(item.start, item.end)
        }
        for item in snapshot.lowerThirds {
            protect(item.start, item.end)
        }
        for item in snapshot.drawings {
            protect(item.start, item.end)
        }
        // 作り方で付けた効果は、映像と一緒に短くなってよい
        let added = Set(snapshot.autoEditReport?.additions?.effects ?? [])
        for item in snapshot.videoEffects where !added.contains(item.id) {
            protect(item.start, item.end)
        }
        for marker in snapshot.markers where !marker.fromBGM {
            protect(marker.time - 0.15, marker.time + 0.15)
        }

        if snapshot.audio.bgmURL != nil, snapshot.audio.bgmIsPartial {
            let music = snapshot.audio.bgmRange(
                total: CompositionBuilder.totalDuration(for: snapshot)
            )
            protect(music.start, music.end)
        }

        return result
    }

    /// 音声のあるクリップでは、既存の音声解析が無音と確認した所だけを使う。
    /// 音声を読めなかった場合は、そのクリップを変更しない。
    private static func shorteningCandidates(
        snapshot: ProjectSnapshot,
        original: ProjectSnapshot,
        recipe: AutoEditReport.Recipe,
        change: AutoEditTalk.QuickChange
    ) async throws -> [Candidate] {
        let layout = CompositionBuilder.timelineLayout(for: snapshot)
        let origins = ClipOrigin.assign(snapshot.clips, to: original.clips)
        let protected = protectedRanges(
            snapshot: snapshot,
            original: original,
            recipe: recipe
        )
        let eligible = recipe.editableClipIDs.map { Set($0) }
        var result: [Candidate] = []

        for (i, clip) in snapshot.clips.enumerated() {
            try Task.checkCancellation()
            guard layout.indices.contains(i),
            origins.indices.contains(i),
            let origin = origins[i],
            original.clips.indices.contains(origin),
            !clip.isReversed,
            !clip.isStill,
            !clip.transition.isActive,
            clip.multicam.angles.isEmpty else {
                continue
            }

            if let eligible, !eligible.contains(clip.id) {
                continue
            }

            if i > 0 && snapshot.clips[i - 1].transition.isActive {
                continue
            }

            let placement = layout[i]
            let lower = placement.start + edgeMargin
            let upper = placement.end - edgeMargin

            guard upper - lower >= minimumCut else { continue }

            var available: [Range] = []

            if clip.hasAudio {
                do {
                    let silence = try await AudioAnalysis.detectSilence(
                        in: clip.url,
                        start: clip.startTime,
                        end: clip.endTime,
                        thresholdDB: -43,
                        minimumDuration: change == .faster ? 0.85 : 1.15,
                        padding: change == .faster ? 0.16 : 0.25
                    )
                    try Task.checkCancellation()

                    for gap in silence {
                        let a = placement.start
                        + clip.outputOffset(atSourceTime: gap.start)
                        let b = placement.start
                        + clip.outputOffset(atSourceTime: gap.end)

                        let start = max(lower, a)
                        let end = min(upper, b)

                        if end - start >= minimumCut {
                            available.append((start: start, end: end))
                        }
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    try Task.checkCancellation()
                    continue
                }
            } else {
                // 音声のない素材は、頭と終わりを残して中間だけを候補にする。
                let length = upper - lower
                let margin = min(1.2, length * 0.2)
                let start = lower + margin
                let end = upper - margin
                if end - start >= minimumCut {
                    available.append((start: start, end: end))
                }
            }

            let safe = EditorProject.subtracting(
                protected,
                from: available,
                minimumLength: minimumCut
            )

            for range in safe {
                result.append(Candidate(
                        clipIndex: i,
                        originalIndex: origin,
                        start: range.start,
                        end: range.end
                    ))
            }
        }

        return result
    }

    /// 短くする場合は長い空白から、テンポを上げる場合は各所を少しずつ詰める。
    static func selectedCuts(
        _ candidates: [Candidate],
        duration: Double,
        change: AutoEditTalk.QuickChange
    ) -> [Candidate] {
        guard duration > minimumResult else { return [] }

        let maximum = min(
            duration - minimumResult,
            duration * (change == .faster ? 0.12 : 0.25)
        )
        guard maximum >= minimumCut else { return [] }

        let sorted: [Candidate]
        if change == .faster {
            sorted = candidates.sorted { $0.start < $1.start }
        } else {
            sorted = candidates.sorted {
                if abs($0.duration - $1.duration) > 0.001 {
                    return $0.duration > $1.duration
                }
                return $0.start < $1.start
            }
        }

        var remaining = maximum
        var result: [Candidate] = []

        for item in sorted {
            guard remaining >= minimumCut else { break }

            let limit = change == .faster ? 0.8 : 4.0
            let amount = min(item.duration, min(limit, remaining))

            guard amount >= minimumCut else { continue }

            let middle = (item.start + item.end) * 0.5
            var cut = item
            cut.start = middle - amount * 0.5
            cut.end = middle + amount * 0.5

            if result.contains(where: {
                    $0.start < cut.end && $0.end > cut.start
                }) {
                continue
            }

            result.append(cut)
            remaining -= amount
        }

        return result.sorted { $0.start < $1.start }
    }

    /// 作品のコピーに適用する。確認が通るまで利用者の作品は変更しない。
    static func shorten(
        snapshot: ProjectSnapshot,
        candidates: [Candidate],
        change: AutoEditTalk.QuickChange
    ) -> Result? {
        guard change == .shorter || change == .faster,
        var report = snapshot.autoEditReport,
        var recipe = report.recipe,
        let original = report.original.first else {
            return nil
        }

        let oldDuration = CompositionBuilder.totalDuration(for: snapshot)
        let layout = CompositionBuilder.timelineLayout(for: snapshot)
        let protected = protectedRanges(
            snapshot: snapshot,
            original: original,
            recipe: recipe
        )
        let eligible = recipe.editableClipIDs.map { Set($0) }
        let origins = ClipOrigin.assign(snapshot.clips, to: original.clips)

        let safe = candidates.filter { item in
            guard snapshot.clips.indices.contains(item.clipIndex),
            original.clips.indices.contains(item.originalIndex),
            layout.indices.contains(item.clipIndex),
            origins.indices.contains(item.clipIndex),
            origins[item.clipIndex] == item.originalIndex,
            item.start.isFinite,
            item.end.isFinite,
            item.duration >= minimumCut else {
                return false
            }

            let clip = snapshot.clips[item.clipIndex]
            let place = layout[item.clipIndex]

            if let eligible, !eligible.contains(clip.id) {
                return false
            }

            guard !clip.isReversed,
            !clip.isStill,
            !clip.transition.isActive,
            clip.multicam.angles.isEmpty,
            item.start >= place.start + edgeMargin - 0.001,
            item.end <= place.end - edgeMargin + 0.001 else {
                return false
            }

            if item.clipIndex > 0,
            snapshot.clips[item.clipIndex - 1].transition.isActive {
                return false
            }

            return !protected.contains {
                $0.start < item.end && $0.end > item.start
            }
        }

        let cuts = selectedCuts(
            safe,
            duration: oldDuration,
            change: change
        )
        guard !cuts.isEmpty else { return nil }

        var sourceCuts: [AutoEditShotHint] = []
        var reasons: [AutoEditReport.Reason] = []
        let reason = change == .faster
            ? String(localized: "テンポを上げるために詰めた場面")
            : String(localized: "短くするために詰めた場面")

        for cut in cuts {
            let clip = snapshot.clips[cut.clipIndex]
            let origin = original.clips[cut.originalIndex]
            let place = layout[cut.clipIndex]
            let a = clip.sourceTime(atOutputOffset: cut.start - place.start)
            let b = clip.sourceTime(atOutputOffset: cut.end - place.start)

            guard b > a + 0.01 else { return nil }
            guard a >= origin.startTime - 0.05,
            b <= origin.endTime + 0.05 else {
                return nil
            }

            sourceCuts.append(AutoEditShotHint(
                    clipID: origin.id,
                    start: a,
                    end: b
                ))
            reasons.append(AutoEditReport.Reason(
                    clip: cut.originalIndex,
                    start: a,
                    end: b,
                    text: reason,
                    kind: change == .faster ? "faster" : "shorter"
                ))
        }

        let draft = EditorProject()
        draft.restore(snapshot)

        let removed = draft.removeOutputRanges(
            cuts.map { (start: $0.start, end: $0.end) }
        )

        guard removed > 0.05, !draft.clips.isEmpty else { return nil }

        let after = draft.snapshot()
        let newDuration = CompositionBuilder.totalDuration(for: after)

        guard newDuration >= minimumResult - 0.01,
        newDuration < oldDuration - 0.05,
        preservesItems(before: snapshot, after: after) else {
            return nil
        }

        let keepHints = AutoEditScenes.merged(
            recipe.keeps + (recipe.restoredKeeps ?? [])
        )

        guard keepsArePreserved(
            hints: keepHints,
            original: original,
            before: snapshot,
            after: after
        ) else {
            return nil
        }

        let existing = remainingAutomaticCuts(
            recipe.automaticCuts ?? automaticHints(from: report),
            current: snapshot.clips,
            original: original
        )

        recipe.automaticCuts = AutoEditScenes.merged(existing + sourceCuts)

        let previouslyEditable = Set(
            recipe.editableClipIDs ?? snapshot.clips.map(\.id)
        )
        let oldIDs = Set(snapshot.clips.map(\.id))

        recipe.editableClipIDs = after.clips.compactMap { clip in
            if previouslyEditable.contains(clip.id) || !oldIDs.contains(clip.id) {
                return clip.id
            }
            return nil
        }

        if change == .faster {
            recipe.settings.pace = .fast
        }

        recipe.settings.targetDuration = newDuration
        recipe.settings.automaticLength = false

        report.original = after.autoEditReport?.original ?? report.original
        report.recipe = recipe
        report.reasons.append(contentsOf: reasons)

        let seconds = max(1, Int((oldDuration - newDuration).rounded()))
        let message: String
        if change == .faster {
            message = String(localized: "話の間を詰めて、約 \(seconds) 秒短くしました(ポイントは使っていません)。")
        } else {
            message = String(localized: "約 \(seconds) 秒短くしました(ポイントは使っていません)。")
        }

        let seek = max(0, (cuts.first?.start ?? 0) - 0.5)

        report.notes = [message]
        report.requests = AutoEditFreeVerification.quickResult(
            original: original,
            before: snapshot,
            after: after,
            recipe: recipe,
            change: change
        )

        var result = after
        result.autoEditReport = report
        return Result(
            snapshot: result,
            seekTime: min(seek, newDuration),
            message: message
        )
    }

    /// 自動編集で消していた区間だけを復元する。
    /// あとから利用者が削った区間は復元しない。
    /// seconds: 長くする秒数。最後の場面は、ここまでで止まるように途中で終わらせる(前は、頼まれた長さを大きく超えた)
    static func expand(
        snapshot: ProjectSnapshot,
        change: AutoEditTalk.QuickChange,
        seconds: Double? = nil,
        isLimit: Bool = false
    ) async throws -> Result? {
        guard change == .longer || change == .slower,
        var report = snapshot.autoEditReport,
        var recipe = report.recipe,
        let original = report.original.first else {
            return nil
        }

        let allowed = recipe.automaticCuts ?? automaticHints(from: report)
        guard !allowed.isEmpty else { return nil }

        let oldDuration = CompositionBuilder.totalDuration(for: snapshot)
        let little = change == .slower
            ? max(1.0, oldDuration * 0.12)
            : max(2.0, oldDuration * 0.30)
        var target = seconds ?? little
        /// 足してよい、いちばん長い秒数
        var room = isLimit ? target : Double.infinity
        // 「1分以内で」と頼まれた動画を少し長くするときは、その長さまで。もう余りが無ければ、「もう少し長く」だけは超えてよい
        // (「ゆったり」は、長さの頼みではないので、いつも守る)
        if seconds == nil, let most = recipe.settings.most {
            let left = most - CompositionBuilder.playbackDuration(for: snapshot)
            if change == .slower, left < 0.5 { return nil }
            if change == .slower || left >= 2 {
                room = left
                target = min(target, left)
            }
        }
        let musicLevel = loweredLevel(snapshot.clips)
        let detached = Set(snapshot.narration.filter { $0.track != nil }.map(\.url))
        let lines = AutoEditScenes.lines(in: original)

        let draft = EditorProject()
        draft.restore(snapshot)

        var added = 0.0
        var firstTime: Double?
        var restoredCount = 0
        var attempted = Set<String>()

        let initial = report.cutScenes(current: snapshot.clips)
        let candidates = sortedScenes(
            initial,
            current: snapshot.clips,
            original: original,
            change: change
        )

        for item in candidates {
            try Task.checkCancellation()
            if added >= target - 0.3 || (seconds == nil && restoredCount >= 12) { break }
            if attempted.contains(item.id) { continue }
            attempted.insert(item.id)

            guard !item.isManual,
            original.clips.indices.contains(item.scene.clipIndex),
            isCovered(item.scene, by: allowed) else {
                continue
            }

            let source = original.clips[item.scene.clipIndex]
            guard ProjectStore.unavailablePhotoReference(for: source.url) == nil,
            !source.isReversed,
            source.multicam.angles.isEmpty,
            let (scene, isCut) = await fitted(
                item.scene,
                seconds: target - added,
                slack: seconds == nil ? max(1, little / 2) : 0.3,
                room: room - added,
                source: source,
                lines: lines[item.scene.clipIndex],
                current: mainLine(draft.clips, originals: original.clips),
                allowed: allowed
            ) else {
                continue
            }

            if change == .slower {
                guard isAdjacent(
                    scene,
                    current: draft.clips,
                    original: original
                ) else {
                    continue
                }
            }

            // 同じ素材を複数回使っている場合にも、まだ入っていないか再確認する。
            // (一覧の分け目は、残りの長さで変わるので比べない。前は、長い素材だと 1 か所しか戻せなかった)
            guard report.isMissing(scene, current: draft.clips) else { continue }

            let beforeInsert = draft.snapshot()
            let beforeLength = CompositionBuilder.totalDuration(for: beforeInsert)
            let previousIDs = Set(beforeInsert.clips.map(\.id))

            guard let time = draft.restoreCutScene(scene, from: report) else {
                draft.restore(beforeInsert)
                continue
            }

            let inserted = draft.clips.firstIndex {
                !previousIDs.contains($0.id)
            }

            guard let inserted else {
                draft.restore(beforeInsert)
                continue
            }

            // 手動のミュート・音量・「音をきれいに」は、隣接する同じ素材から引き継ぐ。
            matchSound(in: &draft.clips, at: inserted, detached: detached)
            // 曲のためにほかの場面を小さくしてあれば、同じだけ小さくする。話している場面は小さくしない
            // (前は、となりの場面のままだったので、声が聞こえなくなったり、そこだけ大きく鳴ったりした)
            if let musicLevel, draft.clips[inserted].hasAudio, !draft.clips[inserted].isMuted, !draft.clips[inserted].isStill {
                let sound = draft.clips[inserted].audio
                if sound.ownVolume != nil || sound.volume == 1 {
                    if try await isTalking(draft.clips[inserted], in: snapshot) {
                        draft.clips[inserted].audio.undoLowering()
                    } else if sound.ownVolume == nil {
                        draft.clips[inserted].audio.lower(to: musicLevel)
                    }
                }
            }

            let afterInsert = draft.snapshot()
            let newLength = CompositionBuilder.totalDuration(for: afterInsert)

            guard newLength > beforeLength + 0.05,
            preservesItems(before: beforeInsert, after: afterInsert),
            insertionIsSafe(
                before: beforeInsert,
                after: afterInsert,
                insertedIndex: inserted
            ) else {
                draft.restore(beforeInsert)
                continue
            }

            if firstTime == nil { firstTime = time }
            added += newLength - beforeLength
            restoredCount += 1

            // 戻した場面を「必ず残す場面」にはしない(次に「短くして」と頼まれたときに、短くできなくなる)
            var ids = recipe.editableClipIDs ?? snapshot.clips.map(\.id)
            ids.append(draft.clips[inserted].id)
            recipe.editableClipIDs = ids

            // 頼まれた長さに合わせて途中で終わらせたら、おしまい(残りの 1 秒足らずを、別の場面で埋めない)
            if isCut { break }
            await Task.yield()
        }

        try Task.checkCancellation()
        guard restoredCount > 0, let firstTime else { return nil }

        let newDuration = CompositionBuilder.totalDuration(for: draft.snapshot())

        if change == .slower {
            recipe.settings.pace = .slow
        }

        recipe.settings.targetDuration = newDuration
        recipe.settings.automaticLength = false
        // すでに自動で戻した区間を、次回の自動復元候補から取り除く。
        // 利用者がそのあと自分で削った場合に再び自動で戻さない。
        recipe.automaticCuts = remainingAutomaticCuts(
            allowed,
            current: draft.clips,
            original: original
        )
        report.recipe = recipe

        let gained = max(1, Int((newDuration - oldDuration).rounded()))

        var message: String
        if change == .slower {
            message = String(localized: "場面の前後に余裕を持たせ、約 \(gained) 秒長くしました(ポイントは使っていません)。")
        } else {
            message = String(localized: "\(restoredCount) か所を戻し、約 \(gained) 秒長くしました(ポイントは使っていません)。")
        }

        if snapshot.textClips.contains(where: { $0.isMosaic }) {
            message += "\n" + String(localized: "戻した場面にもモザイクが必要か確認してください。")
        }

        report.notes = [message]
        report.requests = AutoEditFreeVerification.quickResult(
            original: original,
            before: snapshot,
            after: draft.snapshot(),
            recipe: recipe,
            change: change
        )

        var result = draft.snapshot()
        result.autoEditReport = report

        return Result(
            snapshot: result,
            seekTime: max(0, min(firstTime, newDuration)),
            message: message
        )
    }

    // MARK: 戻す長さ

    /// これより短い間(出力の秒)は、戻す場面とつなげる(前に戻した場面が、言葉の切れ目で少し早く終わっていることがある)
    private static let smallGap = 1.1

    /// 始まりに出した見どころ(撮った順でない、先頭の 1 つ)を除いた並び
    private static func mainLine(_ clips: [Clip], originals: [Clip]) -> [Clip] {
        ScenePlacement.opensWithHighlight(ScenePlacement.items(clips, originals: originals)) ? Array(clips.dropFirst()) : clips
    }

    /// 戻す場面を、残っている場面につなげて、seconds 秒(出力の秒)までにする。slack 秒までの超えなら、場面を分けずに全部戻す。
    /// 途中で終わる所は、言葉の途中にならないように、すぐそばのいちばん静かな所にする。どちらも、room 秒は超えない。
    /// 短すぎて、一瞬だけ映ることになるときは nil。isCut: 長さに合わせて途中で終わらせたか
    private static func fitted(
        _ item: AutoEditScene,
        seconds: Double,
        slack: Double,
        room: Double,
        source: Clip,
        lines: [AutoEditScenes.Line],
        current: [Clip],
        allowed: [AutoEditShotHint]
    ) async -> (scene: AutoEditScene, isCut: Bool)? {
        func offset(_ time: Double) -> Double { source.outputOffset(atSourceTime: time) }
        func time(_ offset: Double) -> Double { source.sourceTime(atOutputOffset: offset) }
        let over = seconds.isFinite ? max(0, room - seconds) : 0
        let slack = min(slack, over)
        var scene = item
        if source.isStill {
            // 写真は、残りの秒数だけ見せる。短すぎるなら足さない
            guard offset(item.end) - offset(item.start) > seconds + slack else { return (item, false) }
            guard seconds >= 1.5 else { return nil }
            scene.end = time(offset(item.start) + seconds)
            return (scene, true)
        }

        // 残っている場面の、すぐ前とすぐ後ろ
        let key = ClipOrigin.key(source)
        let same = current.filter { ClipOrigin.key($0) == key }
        let before = same.map(\.endTime).filter { $0 < item.start + 0.08 }.max()
        let after = same.map(\.startTime).filter { $0 > item.end - 0.08 }.min()
        var joined = item
        if let before, offset(item.start) - offset(before) <= smallGap { joined.start = max(before, source.startTime) }
        if let after, offset(after) - offset(item.end) <= smallGap { joined.end = min(after, source.endTime) }
        if joined.end > joined.start, isCovered(joined, by: allowed) { scene = joined }

        let followsBefore = before.map { abs(scene.start - $0) < 0.08 } ?? false
        let leadsAfter = after.map { abs($0 - scene.end) < 0.08 } ?? false
        // 途中で終わっている(絵が切り替わる)端
        var opensStart = !followsBefore && scene.start > source.startTime + 0.05
        var opensEnd = !leadsAfter && scene.end < source.endTime - 0.05
        let last = offset(scene.end)
        let length = last - offset(scene.start)
        let isCut = length > seconds + slack
        // 言葉の切れ目が、頼まれた長さの少し先にあれば、そこまで
        var spareStart = 0.0
        if isCut {
            if leadsAfter, !followsBefore {
                scene.start = time(last - seconds)
                (opensStart, spareStart) = (true, min(0.5, over, length - seconds))
            } else {
                scene.end = time(offset(scene.start) + seconds)
                opensEnd = true
            }
        }
        // 全部戻すときは、あとで続きも戻るので、探さない
        if seconds.isFinite {
            let reach = min(1, min(length, seconds) * 0.35)
            if opensStart {
                let start = offset(scene.start)
                scene.start = await calmPlace(in: source, lines: lines, from: time(start - spareStart), to: time(start + reach),
                                              near: scene.start)
                // 始まりを遅らせた分は、終わりをのばす
                if isCut, opensEnd { scene.end = time(min(offset(scene.start) + seconds, last)) }
            }
            if opensEnd {
                let end = offset(scene.end)
                let spare = isCut ? min(0.5, over, last - end) : 0
                scene.end = await calmPlace(in: source, lines: lines, from: time(end - reach), to: time(end + spare), near: scene.end)
            }
        }
        if isCut, offset(scene.end) - offset(scene.start) < (followsBefore || leadsAfter ? 0.3 : 1.2) { return nil }
        return (scene, isCut)
    }

    /// from〜to(元素材の秒)の中の、言葉の切れ目。near に近いほどよい。音を読めなければ near。lines: 付いていた字幕(元素材の秒)
    private static func calmPlace(in clip: Clip, lines: [AutoEditScenes.Line], from: Double, to: Double, near: Double) async -> Double {
        // 端そのものも選べるように、少し外まで調べる
        let half = Double(calmWidth) / 2 * AudioAnalysis.silenceWindow
        let start = max(clip.startTime, from - half)
        let end = min(clip.endTime, to + half)
        guard clip.hasAudio, !clip.isMuted, end - start > 0.3,
        let levels = try? await AudioAnalysis.levels(in: clip.url, start: start, end: end) else {
            return near
        }
        return min(max(calmPlace(levels, from: start, near: near, lines: lines), from), to)
    }

    /// 静かかどうかを見る長さ(20 ms の窓の数)
    private static let calmWidth = 8

    /// levels: from 秒から 20 ms ごとの音の大きさ(dBFS)。1 秒離れるのは 8 dB、字幕の途中なのは 15 dB うるさいのと同じに数える
    static func calmPlace(_ levels: [Float], from: Double, near: Double, lines: [AutoEditScenes.Line] = []) -> Double {
        guard levels.count >= calmWidth else { return near }
        var place = near
        var least = Double.greatestFiniteMagnitude
        for start in 0...(levels.count - calmWidth) {
            let loudest = levels[start..<(start + calmWidth)].max() ?? 0
            let time = from + (Double(start) + Double(calmWidth) / 2) * AudioAnalysis.silenceWindow
            let isInside = lines.contains { time > $0.start + 0.1 && time < $0.end - 0.1 }
            let score = Double(max(loudest, -55)) + abs(time - near) * 8 + (isInside ? 15 : 0)
            if score < least {
                least = score
                place = time
            }
        }
        return place
    }

    /// 戻した場面 clips[index] の音を、ほかの場面にそろえる(消音・音の効果。keepsVolume でなければ音量も)。
    /// 同じ素材の場面があれば、いちばん近いものと同じに。はじめて出てくる素材なら、全部の場面で同じものだけ。
    /// detached: 音を映像から分けてある素材(映像の消音は、分けたためのものなので、戻した場面には写さない)
    static func matchSound(in clips: inout [Clip], at index: Int, keepsVolume: Bool = false, detached: Set<URL> = []) {
        guard clips.indices.contains(index) else { return }
        let made = clips[index]
        let others = clips.enumerated().filter { $0.offset != index }.map(\.element)
        let key = ClipOrigin.key(made)
        func gap(_ other: Clip) -> Double {
            min(abs(other.endTime - made.startTime), abs(other.startTime - made.endTime))
        }
        if let near = others.filter({ ClipOrigin.key($0) == key }).min(by: { gap($0) < gap($1) }) {
            var audio = near.audio
            // となりの場面まで音を続けるのは、その場面だけのこと
            audio.audioLeadIn = 0
            audio.audioTailOut = 0
            // 曲を小さくして聞かせるのは、始まりといちばんの技だけ
            audio.leadsMusic = made.audio.leadsMusic
            if keepsVolume {
                audio.gain = made.audio.gain
                audio.volume = made.audio.volume
                audio.ownVolume = made.audio.ownVolume
            }
            clips[index].isMuted = detached.contains(near.url) ? made.isMuted : near.isMuted
            clips[index].audio = audio
            return
        }
        let sounded = others.filter { $0.hasAudio && !$0.isStill }
        guard made.hasAudio, let first = sounded.first else { return }
        let attached = sounded.filter { !detached.contains($0.url) }
        if !attached.isEmpty, attached.allSatisfy(\.isMuted) { clips[index].isMuted = true }
        if let cleanup = first.audio.effects.cleanup, sounded.allSatisfy({ $0.audio.effects.cleanup == cleanup }) {
            clips[index].audio.effects.clean(cleanup)
        }
    }

    /// 曲を聞かせるために、話していない場面の音を小さくしてある割合(小さくしていなければ nil)
    private static func loweredLevel(_ clips: [Clip]) -> Float? {
        for clip in clips {
            if let own = clip.audio.ownVolume, own > 0.01, clip.audio.volume < own { return clip.audio.volume / own }
        }
        return nil
    }

    /// 話し声の入っている場面か(この場面の音だけを調べる。目安はおまかせ編集と同じ)
    private static func isTalking(_ clip: Clip, in snapshot: ProjectSnapshot) async throws -> Bool {
        var alone = snapshot
        alone.clips = [clip]
        alone.subtitles = []
        try await HighlightAnalyzer.ensureVoiceRuns(snapshot: alone, progress: nil)
        let voice = SpeechGuard(snapshot: alone, pad: 0.15)
        let share = max(voice.speechCoverage(start: clip.startTime, end: clip.endTime, clip: 0),
                        voice.soundCoverage(start: clip.startTime, end: clip.endTime, clip: 0))
        return share >= (clip.outputDuration > 12 ? 0.1 : 0.3)
    }

    private static func sortedScenes(
        _ input: [AutoEditCutScene],
        current: [Clip],
        original: ProjectSnapshot,
        change: AutoEditTalk.QuickChange
    ) -> [AutoEditCutScene] {
        input.sorted { lhs, rhs in
            let a = isAdjacent(lhs.scene, current: current, original: original)
            let b = isAdjacent(rhs.scene, current: current, original: original)

            if a != b { return a }
            if change == .slower {
                if abs(lhs.scene.duration - rhs.scene.duration) > 0.01 {
                    return lhs.scene.duration < rhs.scene.duration
                }
            } else {
                let leftSpeech = !lhs.scene.text.isEmpty
                let rightSpeech = !rhs.scene.text.isEmpty
                if leftSpeech != rightSpeech { return leftSpeech }
            }

            if lhs.scene.clipIndex != rhs.scene.clipIndex {
                return lhs.scene.clipIndex < rhs.scene.clipIndex
            }

            return lhs.scene.start < rhs.scene.start
        }
    }

    private static func distance(
        _ clip: Clip,
        to scene: AutoEditScene
    ) -> Double {
        min(
            abs(clip.endTime - scene.start),
            abs(clip.startTime - scene.end)
        )
    }

    private static func isAdjacent(
        _ scene: AutoEditScene,
        current: [Clip],
        original: ProjectSnapshot
    ) -> Bool {
        guard original.clips.indices.contains(scene.clipIndex) else {
            return false
        }

        let key = ClipOrigin.key(original.clips[scene.clipIndex])

        return current.contains { clip in
            ClipOrigin.key(clip) == key && distance(clip, to: scene) < 0.08
        }
    }

    static func remainingAutomaticCuts(
        _ allowed: [AutoEditShotHint],
        current: [Clip],
        original: ProjectSnapshot
    ) -> [AutoEditShotHint] {
        let assignment = ClipOrigin.assign(
            current,
            to: original.clips
        )

        var remaining: [AutoEditShotHint] = []

        for hint in allowed {
            guard let index = original.clips.firstIndex(where: {
                    $0.id == hint.clipID
                }) else {
                continue
            }

            var existing: [(start: Double, end: Double)] = []

            for (i, clip) in current.enumerated() {
                guard assignment.indices.contains(i),
                assignment[i] == index else {
                    continue
                }

                if clip.isStill {
                    existing.append((start: hint.start, end: hint.end))
                } else {
                    existing.append((
                            start: clip.startTime,
                            end: clip.endTime
                        ))
                }
            }

            let missing = EditorProject.subtracting(
                existing,
                from: [(start: hint.start, end: hint.end)],
                minimumLength: 0.05
            )

            for interval in missing {
                remaining.append(
                    AutoEditShotHint(
                        clipID: hint.clipID,
                        start: interval.start,
                        end: interval.end
                    )
                )
            }
        }

        return AutoEditScenes.merged(remaining)
    }

    static func automaticHints(
        from report: AutoEditReport
    ) -> [AutoEditShotHint] {
        guard let original = report.original.first else { return [] }

        let hints: [AutoEditShotHint] = report.reasons.compactMap { reason in
            guard original.clips.indices.contains(reason.clip),
            reason.end > reason.start else {
                return nil
            }
            return AutoEditShotHint(
                clipID: original.clips[reason.clip].id,
                start: reason.start,
                end: reason.end
            )
        }

        return AutoEditScenes.merged(hints)
    }

    private static func isCovered(
        _ scene: AutoEditScene,
        by hints: [AutoEditShotHint]
    ) -> Bool {
        let same = hints.filter { $0.clipID == scene.clipID }
        let ranges = same.map { (start: $0.start, end: $0.end) }
        let left = EditorProject.subtracting(
            ranges,
            from: [(start: scene.start, end: scene.end)],
            minimumLength: 0.02
        )
        return left.isEmpty
    }

    /// 既存の手直し項目が消えた場合は、変更を採用しない。
    static func preservesItems(
        before: ProjectSnapshot,
        after: ProjectSnapshot
    ) -> Bool {
        guard Set(before.subtitles.map(\.id))
            .isSubset(of: Set(after.subtitles.map(\.id))),
        Set(before.textClips.map(\.id))
            .isSubset(of: Set(after.textClips.map(\.id))),
        Set(before.overlays.map(\.id))
            .isSubset(of: Set(after.overlays.map(\.id))),
        Set(before.narration.map(\.id))
            .isSubset(of: Set(after.narration.map(\.id))),
        Set(before.drawings.map(\.id))
            .isSubset(of: Set(after.drawings.map(\.id))),
        Set(before.videoEffects.map(\.id))
            .isSubset(of: Set(after.videoEffects.map(\.id))),
        Set(before.titleCards.map(\.id))
            .isSubset(of: Set(after.titleCards.map(\.id))),
        Set(before.lowerThirds.map(\.id))
            .isSubset(of: Set(after.lowerThirds.map(\.id))),
        before.audio.bgmURL == after.audio.bgmURL,
        before.audio.bgmName == after.audio.bgmName,
        before.audio.bgmVolume == after.audio.bgmVolume,
        before.audio.originalVolume == after.audio.originalVolume else {
            return false
        }

        for clip in before.clips {
            guard let remaining = after.clips.first(where: { $0.id == clip.id }),
            remaining.isMuted == clip.isMuted,
            remaining.audio.volume == clip.audio.volume else {
                return false
            }
        }

        for cue in before.subtitles {
            // 途中で切れていた字幕に、続きの言葉が戻るのはよい
            guard let remaining = after.subtitles.first(where: { $0.id == cue.id }),
            remaining.text == cue.text || CutCaption.isCompleted(cue, by: remaining) else {
                return false
            }
        }

        for item in before.textClips where item.isMosaic {
            guard after.textClips.contains(where: {
                    $0.id == item.id && $0.isMosaic
                }) else {
                return false
            }
        }

        return true
    }

    /// 挿入によって手動字幕や重ね素材を途中で分断する場合は採用しない。
    private static func insertionIsSafe(
        before: ProjectSnapshot,
        after: ProjectSnapshot,
        insertedIndex: Int
    ) -> Bool {
        let layout = CompositionBuilder.timelineLayout(for: before)
        let edge: Double

        if insertedIndex == 0 {
            edge = 0
        } else {
            guard layout.indices.contains(insertedIndex - 1) else {
                return false
            }
            edge = layout[insertedIndex - 1].end
        }

        func crosses(_ start: Double, _ end: Double) -> Bool {
            start < edge - 0.01 && end > edge + 0.01
        }

        if before.subtitles.contains(where: { crosses($0.start, $0.end) }) {
            return false
        }
        if before.overlays.contains(where: { crosses($0.start, $0.end) }) {
            return false
        }
        if before.narration.contains(where: { crosses($0.start, $0.end) }) {
            return false
        }
        if before.drawings.contains(where: { crosses($0.start, $0.end) }) {
            return false
        }
        if before.videoEffects.contains(where: { crosses($0.start, $0.end) }) {
            return false
        }
        if before.titleCards.contains(where: { crosses($0.start, $0.end) }) {
            return false
        }
        if before.lowerThirds.contains(where: { crosses($0.start, $0.end) }) {
            return false
        }

        // 切れ目をまたいで隠しているときは、戻した場面もずっと隠れていること
        if before.textClips.contains(where: { $0.isMosaic && crosses($0.start, $0.end) }), !isHidden(after, at: insertedIndex) {
            return false
        }
        for item in before.textClips where !item.isMosaic && crosses(item.start, item.end) {
            guard let moved = after.textClips.first(where: { $0.id == item.id }),
            moved.duration >= item.duration - 0.01 else {
                return false
            }
        }

        // 自分で、となりの場面まで音を続けてある所には入れない(戻した場面の同じ音と、二重に鳴る)
        if insertedIndex > 0, before.clips.indices.contains(insertedIndex - 1),
        before.clips[insertedIndex - 1].audio.audioTailOut > 0.01 {
            return false
        }
        if before.clips.indices.contains(insertedIndex), before.clips[insertedIndex].audio.audioLeadIn > 0.01 {
            return false
        }

        // つなぎの効果のある所: 前後が重なる古いつなぎ方では、重なっている所の字幕などがずれるので、入れない。
        // 効果は restoreCutScene が付け直すので、短くなりすぎないことだけを見る
        // (前は、効果のある所には何も戻せなかった。素材が変わるたびに効果が付く作り方では、ほとんど長くできなかった)
        if insertedIndex > 0,
        before.clips.indices.contains(insertedIndex - 1),
        before.clips[insertedIndex - 1].transition.isActive {
            let effect = before.clips[insertedIndex - 1].transition
            guard effect.keepsContent, after.clips.indices.contains(insertedIndex) else { return false }
            return after.clips[insertedIndex].outputDuration >= effect.duration
                || (!after.clips[insertedIndex].transition.isActive && !after.clips[insertedIndex - 1].transition.isActive)
        }

        return true
    }

    /// クリップが映っている間、ずっとモザイクで隠れているか
    private static func isHidden(_ snapshot: ProjectSnapshot, at index: Int) -> Bool {
        let layout = CompositionBuilder.timelineLayout(for: snapshot)
        guard layout.indices.contains(index) else { return false }
        let hidden = snapshot.textClips.filter(\.isMosaic).map { (start: $0.start, end: $0.end) }
        return EditorProject.subtracting(hidden, from: [(start: layout[index].start, end: layout[index].end)], minimumLength: 0.05).isEmpty
    }

    /// もともと存在していた「必ず残す場面」の区間が欠けていないか確認する。
    static func keepsArePreserved(
        hints: [AutoEditShotHint],
        original: ProjectSnapshot,
        before: ProjectSnapshot,
        after: ProjectSnapshot
    ) -> Bool {
        for hint in hints {
            guard let source = original.clips.first(where: {
                    $0.id == hint.clipID
                }) else {
                return false
            }

            let key = ClipOrigin.key(source)

            let previous: [Range] = before.clips.compactMap { clip in
                guard ClipOrigin.key(clip) == key else { return nil }
                let start = max(hint.start, clip.startTime)
                let end = min(hint.end, clip.endTime)
                guard end > start else { return nil }
                return (start: start, end: end)
            }

            let current: [Range] = after.clips.compactMap { clip in
                guard ClipOrigin.key(clip) == key else { return nil }
                return (start: clip.startTime, end: clip.endTime)
            }

            let missing = EditorProject.subtracting(
                current,
                from: previous,
                minimumLength: 0.03
            )

            if !missing.isEmpty { return false }
        }

        return true
    }

    /// 完成した結果を1回だけ履歴に記録して適用する。
    /// 解析中に別の編集が行われた場合、古い結果で上書きしない。
    @MainActor
    @discardableResult
    static func commit(
        _ result: Result,
        replacing expected: ProjectSnapshot,
        project: EditorProject,
        history: EditorHistory
    ) -> Bool {
        guard !Task.isCancelled,
        project.snapshot() == expected,
        !result.snapshot.clips.isEmpty,
        result.snapshot != expected else {
            return false
        }

        history.record(project)
        project.restore(result.snapshot)
        return true
    }
}
