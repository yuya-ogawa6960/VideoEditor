import Foundation

// MARK: - 新しい作品への型の受け渡し
//
// ホームから新しい作品を開く 1 回だけ使用する。
// 利用者が通常の作品を開いたときには引き継がない。

@MainActor
enum VideoPatternHandoff {
    private static var pending: [UUID: UUID] = [:]

    static func set(patternID: UUID, for projectID: UUID) {
        pending[projectID] = patternID
    }

    static func take(for projectID: UUID) -> VideoPattern? {
        guard let id = pending.removeValue(forKey: projectID) else {
            return nil
        }
        return VideoPatternStore.shared.item(id: id)
    }

    static func clear(for projectID: UUID) {
        pending.removeValue(forKey: projectID)
    }
}

// MARK: - 型の適用に関する判定

enum VideoPatternRules {
    static func canStart(
        hasPattern: Bool,
        clipCount: Int,
        importing: Bool,
        loading: Bool,
        busy: Bool,
        unreadable: Bool
    ) -> Bool {
        hasPattern &&
        clipCount > 0 &&
        !importing &&
        !loading &&
        !busy &&
        !unreadable
    }

    static func settings(
        pattern: VideoPattern,
        footage: Double,
        vertical: Bool
    ) -> AutoEditSettings {
        var value = pattern.settingsForNewMaterial()
        PatternChoice.read(pattern.id).accepted.apply(&value)

        if value.automaticLength {
            value.targetDuration = AutoEditSettings.automaticTarget(
                footage: footage,
                vertical: vertical
            )
        }

        // 全部使う指定(0)はそのまま。
        if !value.targetDuration.isFinite || value.targetDuration < 0 {
            value.targetDuration = 0
        }

        // 新しい素材に前の場面指定を持ち込まない。
        value.planHints = nil
        value.titleText = ""

        return value
    }

    static func prepared(
        _ source: ProjectSnapshot,
        pattern: VideoPattern?
    ) -> ProjectSnapshot {
        guard let pattern else { return source }

        var output = source
        pattern.prepareNewMaterial(&output)
        let accepted = PatternChoice.read(pattern.id).accepted
        accepted.design(&output)

        // いつもの曲。曲がすでにある作品と、BGM を付けない好みを採用した型では入れない。
        if pattern.captionOnly != true, pattern.music.enabled,
           accepted.music != false, let song = pattern.song {
            VideoPatternMusic.apply(song, to: &output)
        }
        return output
    }

    static func finished(
        _ source: ProjectSnapshot,
        pattern: VideoPattern?,
        settings: AutoEditSettings
    ) -> ProjectSnapshot {
        guard let pattern else { return source }

        var output = source

        // 今回は BGM なしと指定されたら、型が入れた曲を外す。
        if settings.wantsMusic == false, let song = pattern.song {
            VideoPatternMusic.strip(song, from: &output)
        }

        // 字幕だけを読み取った型では、色・BGM の設定を上書きしない。
        if pattern.captionOnly == true {
            if !settings.applyLook { pattern.applyReferenceTone(&output) }
            if let v = pattern.referenceMusic, v > 0,
            settings.wantsMusic != false, output.audio.bgmURL != nil {
                output.audio.bgmVolume = v
            }
            return output
        }

        // おまかせ編集で曲の音量が変わるので、完成後に反映する。
        if settings.wantsMusic != false {
            pattern.applyMusicVolume(to: &output)
        }

        // 「こだわり設定」で色味を自動に変えた場合は利用者の選択を優先。
        if !settings.applyLook {
            pattern.color.apply(to: &output)
        }

        return output
    }

    // 型を使った作品だという記録と、編集直後の比較用の値を残す。
    // これが無いと「私の編集の好み」と「今回の変更を型に反映」が手直しを数えられない。
    // 型で作った作品を「もっと短く」などで直したときは、同じ型の記録を引き継ぐ。
    static func stamp(
        _ report: inout AutoEditReport,
        pattern: VideoPattern?,
        previousID: UUID?,
        result: ProjectSnapshot
    ) {
        guard let id = pattern?.id ?? previousID,
        var recipe = report.recipe else {
            return
        }

        recipe.patternID = id
        recipe.patternStart = VideoPatternObservation(
            snapshot: result,
            settings: recipe.settings
        ).encoded
        report.recipe = recipe
    }

    static func shouldUse(
        pattern: VideoPattern?,
        onlyClipID: UUID?,
        isFollowUp: Bool
    ) -> Bool {
        pattern != nil && onlyClipID == nil && !isFollowUp
    }
}

// MARK: - 比較用の設定
//
// 本文、素材 URL、作品名、依頼文、案件条件、フォント名は含めない。

struct VideoPatternObservation: Codable, Equatable {
    var subtitleSize: Double
    var subtitlePosition: String
    var subtitleX: Double
    var subtitleY: Double
    var subtitleColor: String
    var subtitleBackground: Bool
    var subtitleTemplate: String

    var musicEnabled: Bool
    var musicVolume: Double

    var duration: Double
    var pace: String

    var brightness: Double
    var contrast: Double
    var saturation: Double
    var temperature: Double

    init(
        snapshot: ProjectSnapshot,
        settings: AutoEditSettings
    ) {
        let style = snapshot.subtitleStyle
        let music = VideoPattern.Music(snapshot)
        let tone = VideoPattern.Tone(snapshot)

        subtitleSize = Double(style.sizeRatio)
        subtitlePosition = style.position.rawValue
        subtitleX = style.offsetX
        subtitleY = style.offsetY
        subtitleColor = style.color.rawValue
        subtitleBackground = style.hasBackground
        subtitleTemplate = style.template.rawValue

        musicEnabled = music.enabled
        musicVolume = Double(music.volume)

        let seconds = CompositionBuilder.playbackDuration(for: snapshot)
        duration = seconds.isFinite ? max(0, seconds) : 0
        pace = settings.pace.rawValue

        brightness = tone.brightness
        contrast = tone.contrast
        saturation = tone.saturation
        temperature = tone.temperature
    }

    var encoded: Data? {
        try? JSONEncoder().encode(self)
    }

    static func decode(_ data: Data?) -> VideoPatternObservation? {
        guard let data else { return nil }

        return try? JSONDecoder().decode(
            VideoPatternObservation.self,
            from: data
        )
    }
}

// MARK: - 1 作品の最終結果

struct VideoPatternChange: Codable, Equatable {
    let projectID: UUID
    let patternID: UUID

    let before: VideoPatternObservation
    let after: VideoPatternObservation

    // 同じ作品内で何回戻しても、同じ理由は 1 種類として記録する。
    let cutKinds: [String]
    let restoredKinds: [String]

    let exportedAt: Date

    var changedFields: [String] {
        var result: [String] = []

        if abs(after.subtitleSize - before.subtitleSize) >= 0.001 {
            result.append("subtitleSize")
        }

        if after.subtitlePosition != before.subtitlePosition ||
        abs(after.subtitleX - before.subtitleX) >= 0.01 ||
        abs(after.subtitleY - before.subtitleY) >= 0.01 {
            result.append("subtitlePosition")
        }

        if after.subtitleColor != before.subtitleColor ||
        after.subtitleBackground != before.subtitleBackground ||
        after.subtitleTemplate != before.subtitleTemplate {
            result.append("subtitleDesign")
        }

        if after.musicEnabled != before.musicEnabled {
            result.append("musicEnabled")
        }

        if after.musicEnabled && before.musicEnabled &&
        abs(after.musicVolume - before.musicVolume) >= 0.03 {
            result.append("musicVolume")
        }

        if abs(after.duration - before.duration) >= 1 {
            result.append("duration")
        }

        if after.pace != before.pace {
            result.append("pace")
        }

        if abs(after.brightness - before.brightness) >= 0.02 ||
        abs(after.contrast - before.contrast) >= 0.02 ||
        abs(after.saturation - before.saturation) >= 0.02 ||
        abs(after.temperature - before.temperature) >= 0.02 {
            result.append("color")
        }

        return result
    }
}

// MARK: - 画面なしで試せる好みの集計

enum VideoPatternHistoryRules {
    static let maximumProjects = 10

    static let knownKinds: Set<String> = [
        "silence",
        "retake",
        "thinking",
        "lookup",
        "length",
        "quietLength",
        "ai",
        "faster",
        "shorter"
    ]

    static func replacing(
        _ old: [VideoPatternChange],
        with item: VideoPatternChange
    ) -> [VideoPatternChange] {
        var result = old.filter {
            $0.projectID != item.projectID &&
            $0.patternID == item.patternID
        }

        result.insert(item, at: 0)

        return Array(result.prefix(maximumProjects))
    }

    static func kinds(
        report: AutoEditReport,
        current: [Clip]
    ) -> (cut: [String], restored: [String]) {
        guard let original = report.original.first else {
            return ([], [])
        }

        let restored = report.recipe?.restoredKeeps ?? []
        var all = Set<String>()
        var returned = Set<String>()

        let origins = ClipOrigin.assign(current, to: original.clips)

        var visible: [Int: [(Double, Double)]] = [:]

        for (clip, index) in zip(current, origins) {
            guard let index else { continue }
            visible[index, default: []].append(
                (clip.startTime, clip.endTime)
            )
        }

        for reason in report.reasons {
            guard let kind = reason.kind,
            knownKinds.contains(kind),
            original.clips.indices.contains(reason.clip),
            reason.end > reason.start else {
                continue
            }

            all.insert(kind)

            let clipID = original.clips[reason.clip].id

            for hint in restored where hint.clipID == clipID {
                let a = max(reason.start, hint.start)
                let b = min(reason.end, hint.end)

                guard b - a > 0.05 else { continue }

                // 戻したあと再度削除した区間は、戻した好みに数えない。
                let remains = (visible[reason.clip] ?? []).contains {
                    min($0.1, b) - max($0.0, a) > 0.05
                }

                if remains {
                    returned.insert(kind)
                    break
                }
            }
        }

        return (all.sorted(), returned.sorted())
    }

    static func change(
        snapshot: ProjectSnapshot,
        projectID: UUID,
        date: Date = Date()
    ) -> VideoPatternChange? {
        guard let report = snapshot.autoEditReport,
        let recipe = report.recipe,
        let patternID = recipe.patternID,
        let before = VideoPatternObservation.decode(
            recipe.patternStart
        ) else {
            return nil
        }

        let after = VideoPatternObservation(
            snapshot: snapshot,
            settings: recipe.settings
        )

        let reasons = kinds(
            report: report,
            current: snapshot.clips
        )

        return VideoPatternChange(
            projectID: projectID,
            patternID: patternID,
            before: before,
            after: after,
            cutKinds: reasons.cut,
            restoredKinds: reasons.restored,
            exportedAt: date
        )
    }

    static func usedPattern(_ snapshot: ProjectSnapshot?) -> Bool {
        snapshot?.autoEditReport?.recipe?.patternID != nil
    }
}

// MARK: - 端末内の記録
//
// 作品名・文章・素材は保存しない。
// 同じ作品の縦横同時書き出しや SNS パックは上書きする。
// 型そのものを削除したときに記録も削除できるようにする。

@MainActor
enum VideoPatternHistory {
    private static func key(_ id: UUID) -> String {
        "vm.pattern.history.v1." + id.uuidString
    }

    static func records(
        for id: UUID,
        defaults: UserDefaults = .standard
    ) -> [VideoPatternChange] {
        guard let data = defaults.data(forKey: key(id)),
        let values = try? JSONDecoder().decode(
            [VideoPatternChange].self,
            from: data
        ) else {
            return []
        }

        return values
    }

    static func record(
        snapshot: ProjectSnapshot,
        projectID: UUID,
        defaults: UserDefaults = .standard
    ) {
        guard let item = VideoPatternHistoryRules.change(
            snapshot: snapshot,
            projectID: projectID
        ) else {
            return
        }

        let store = VideoPatternStore.shared
        guard !store.unavailable,
        store.item(id: item.patternID) != nil else {
            return
        }

        var choice = PatternChoice.read(item.patternID, defaults: defaults)
        guard choice.enabled else { return }
        let old = records(for: item.patternID, defaults: defaults)
        let next = VideoPatternHistoryRules.replacing(old, with: item)

        guard let data = try? JSONEncoder().encode(next) else {
            return
        }

        // 新しいプロジェクト、または最後に記録したプロジェクトの書き出し直し(最新の結果で数え直す)
        if !old.contains(where: { $0.projectID == item.projectID }) ||
            old.first?.projectID == item.projectID {
            choice.observe(item)
            choice.save(item.patternID, defaults: defaults)
        }
        defaults.set(data, forKey: key(item.patternID))
    }

    static func remove(
        patternID: UUID,
        defaults: UserDefaults = .standard,
        keepTerms: Bool = false
    ) {
        defaults.removeObject(forKey: key(patternID))
        PatternChoice.remove(patternID,defaults:defaults)
        // 用語の辞書を消すのは型そのものを消すときだけ(「好みを初期化」では残す)
        if !keepTerms {
            CaptionTermCleanup.pattern(patternID, defaults: defaults)
        }
    }
}
