import Foundation

// MARK: - 今回の変更を型に反映する
//
// 型で作った作品を手で直したあと、その直しを型そのものに取り込む。
// 何を取り込むかは利用者が項目ごとに選ぶ。勝手には変えない。
// 文章・素材・作品名は型に入れない(曲だけは「いつもの曲」として型専用の場所にコピーする)。

enum VideoPatternUpdate {
    enum Item: String, CaseIterable, Identifiable {
        case subtitle
        case color
        case music
        case song
        case export

        var id: String { rawValue }

        var title: String {
            switch self {
            case .subtitle: return String(localized: "字幕の大きさ・位置・デザイン")
            case .color: return String(localized: "色の傾向")
            case .music: return String(localized: "BGMの有無と音量")
            case .song: return String(localized: "いつもの曲")
            case .export: return String(localized: "書き出し設定")
            }
        }
    }

    /// 型で作った直後から変わった項目(型に取り込めるものだけ)。
    /// 型を使っていない作品、型が消えた作品では空。
    static func items(
        snapshot: ProjectSnapshot,
        projectID: UUID,
        pattern: VideoPattern,
        cap: ResolutionCap = .uhd4k
    ) -> [Item] {
        guard let change = VideoPatternHistoryRules.change(
            snapshot: snapshot,
            projectID: projectID
        ), change.patternID == pattern.id else {
            return []
        }

        let fields = Set(change.changedFields)
        var result: [Item] = []

        if !fields.isDisjoint(with: ["subtitleSize", "subtitlePosition", "subtitleDesign"]),
           subtitleDiffers(snapshot: snapshot, pattern: pattern) {
            result.append(.subtitle)
        }

        // 字幕だけを読み取った型は、色と BGM を型から決めていない。
        guard pattern.captionOnly != true else { return result }

        // すでに型へ取り込んだ項目は、もう一度は出さない。
        if fields.contains("color"), pattern.color != VideoPattern.Tone(snapshot) {
            result.append(.color)
        }

        if !fields.isDisjoint(with: ["musicEnabled", "musicVolume"]),
           pattern.music != VideoPattern.Music(snapshot) {
            result.append(.music)
        }

        if changedSong(snapshot: snapshot, pattern: pattern) {
            result.append(.song)
        }

        // プランの上限で画質が下がっているだけのときは、違いに数えない。
        if pattern.export?.matches(snapshot.canvas, cap: cap) != true {
            result.append(.export)
        }

        return result
    }

    static func subtitleDiffers(snapshot: ProjectSnapshot, pattern: VideoPattern) -> Bool {
        var design = snapshot.subtitleStyle
        design.displayMode = .original

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]

        guard let a = try? encoder.encode(StoredSubtitleStyle(design)),
              let b = try? encoder.encode(pattern.subtitle) else {
            return true
        }
        return a != b
    }

    /// 作品のメインの曲が、型のいつもの曲と違うか(曲を外しただけのときは BGM の有無で扱う)
    static func changedSong(snapshot: ProjectSnapshot, pattern: VideoPattern) -> Bool {
        guard snapshot.audio.bgmURL != nil else { return false }
        guard let song = pattern.song else { return true }
        return !VideoPatternMusic.uses(song, in: snapshot)
    }

    /// 選んだ項目だけを取り込んだ型を返す。曲は呼び出し側でコピーしたものを渡す。
    static func merged(
        _ pattern: VideoPattern,
        from snapshot: ProjectSnapshot,
        items: Set<Item>,
        song: VideoPatternSong? = nil
    ) -> VideoPattern {
        var next = pattern

        if items.contains(.subtitle) {
            // 翻訳の表示方法は新しい作品の言語設定を優先する(型を作るときと同じ)。
            var design = snapshot.subtitleStyle
            design.displayMode = .original
            next.subtitle = StoredSubtitleStyle(design)
        }

        if items.contains(.color) {
            next.color = VideoPattern.Tone(snapshot)
        }

        if items.contains(.music) {
            let music = VideoPattern.Music(snapshot)
            next.music = music
            next.settings.wantsMusic = music.enabled
        }

        if items.contains(.export) {
            next.export = VideoPatternExport(snapshot.canvas)
        }

        if items.contains(.song), let song {
            next.song = song
            // 曲を保存するなら、BGM ありの型にする。
            if !next.music.enabled {
                next.music = VideoPattern.Music(snapshot)
                next.settings.wantsMusic = next.music.enabled
            }
        }

        return next
    }

    /// 型を直した項目は、前に採用した「好み」より型を優先する。
    /// (残すと、型を直しても次の作品で古い好みが上書きしてしまう)
    static func cleared(
        _ accepted: PatternPreferences,
        items: Set<Item>
    ) -> PatternPreferences {
        var next = accepted
        var fields = Set<PatternPreferences.Field>()

        if items.contains(.subtitle) {
            fields.formUnion([.size, .position, .design])
        }

        if items.contains(.music) {
            fields.formUnion([.volume, .music])
        }

        if items.contains(.song), accepted.music == false {
            fields.insert(.music)
        }

        next.accept(PatternPreferences(), fields: fields)
        return next
    }
}

// MARK: - 保存

@MainActor
enum VideoPatternUpdater {
    enum Failure: Error {
        case missing
        case song
        case store
    }

    /// 型を更新する。保存に成功したときだけ、古い曲と古い好みを片づける。
    @discardableResult
    static func save(
        patternID: UUID,
        snapshot: ProjectSnapshot,
        items: Set<VideoPatternUpdate.Item>,
        store: VideoPatternStore = .shared,
        defaults: UserDefaults = .standard
    ) throws -> VideoPattern {
        guard let current = store.item(id: patternID) else {
            throw Failure.missing
        }

        var copied: VideoPatternSong?

        if items.contains(.song) {
            // 曲ごとに別の名前で保存する(同じ名前だと、前の曲のコピーが新しい作品に入る)。
            guard let song = VideoPatternMusic.capture(
                from: snapshot,
                patternID: UUID()
            ) else {
                throw Failure.song
            }
            copied = song
        }

        let next = VideoPatternUpdate.merged(
            current,
            from: snapshot,
            items: items,
            song: copied
        )

        do {
            try store.replace(next)
        } catch {
            if let copied { VideoPatternMusic.remove(copied) }
            throw Failure.store
        }

        if copied != nil, let old = current.song {
            VideoPatternMusic.remove(old)
        }

        var choice = PatternChoice.read(patternID, defaults: defaults)
        let accepted = VideoPatternUpdate.cleared(choice.accepted, items: items)
        if accepted != choice.accepted {
            choice.accepted = accepted
            choice.save(patternID, defaults: defaults)
        }

        return next
    }
}
