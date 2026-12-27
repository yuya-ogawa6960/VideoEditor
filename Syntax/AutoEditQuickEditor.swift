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
    /// seconds: 長くする・短くする秒数(「1 分にして」と頼まれたとき。nil なら少しだけ)
    static func make(
        change: AutoEditTalk.QuickChange,
        snapshot: ProjectSnapshot,
        seconds: Double? = nil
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
                seconds: seconds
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
        for item in snapshot.videoEffects {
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
    static func expand(
        snapshot: ProjectSnapshot,
        change: AutoEditTalk.QuickChange,
        seconds: Double? = nil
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
        let target = seconds ?? little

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
            if added >= target || (seconds == nil && restoredCount >= 12) { break }
            if attempted.contains(item.id) { continue }
            attempted.insert(item.id)

            let scene = item.scene
            guard !item.isManual,
            original.clips.indices.contains(scene.clipIndex),
            isCovered(scene, by: allowed) else {
                continue
            }

            let source = original.clips[scene.clipIndex]
            guard ProjectStore.unavailablePhotoReference(for: source.url) == nil,
            !source.isReversed,
            source.multicam.angles.isEmpty else {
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

            // 同じ素材を複数回使っている場合にも、現在の一覧に残っているか再確認する。
            let missing = report.cutScenes(current: draft.clips)
            guard missing.contains(where: { other in
                    other.scene.clipID == scene.clipID
                        && other.scene.start <= scene.start + 0.01
                        && other.scene.end >= scene.end - 0.01
                }) else {
                continue
            }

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

            // 手動のミュート・音量があるときは、隣接する同じ素材から引き継ぐ。
            let sourceKey = ClipOrigin.key(source)
            let neighbour = beforeInsert.clips
                .filter { ClipOrigin.key($0) == sourceKey }
                .min { lhs, rhs in
                distance(lhs, to: scene) < distance(rhs, to: scene)
            }

            if let neighbour {
                draft.clips[inserted].isMuted = neighbour.isMuted
                draft.clips[inserted].audio = neighbour.audio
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
            guard let remaining = after.subtitles.first(where: { $0.id == cue.id }),
            remaining.text == cue.text else {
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

        if insertedIndex > 0,
        before.clips.indices.contains(insertedIndex - 1),
        before.clips[insertedIndex - 1].transition.isActive {
            return false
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
