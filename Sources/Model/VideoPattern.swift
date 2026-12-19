import Foundation
import Observation

// MARK: - 編集の型
//
// 素材・依頼文・字幕本文・案件条件・AI の課金同意は保存しない。
// 作品全体の字幕デザインと、テキストのマイスタイルは別々に保存する。

struct VideoPattern: Codable, Identifiable {
    let id: UUID
    var name: String
    let createdAt: Date

    let aspect: String
    var subtitle: StoredSubtitleStyle
    let text: StoredSavedTextStyle?
    var settings: AutoEditSettings
    var color: Tone
    var music: Music

    // 写真アプリの完成動画から字幕だけを読み取った型。
    // 以前に保存した型との互換性のため Optional。
    var captionOnly: Bool? = nil
    var referencePace: String? = nil
    var referenceMusic: Float? = nil
    var referenceTone: [Double]? = nil

    // いつもの曲(型専用の置き場所にコピー済み)。以前の型との互換性のため Optional。
    var song: VideoPatternSong? = nil

    // いつもの書き出し設定(VideoPatternExport.swift)。以前の型との互換性のため Optional。
    var export: VideoPatternExport? = nil

    var customTone: Bool { referenceTone?.count == 3 }

    func applyReferenceTone(_ s: inout ProjectSnapshot) {
        guard let v = referenceTone, v.count == 3 else { return }
        for i in s.clips.indices {
            s.clips[i].filter.adjustments.brightness = v[0]
            s.clips[i].filter.adjustments.temperature = v[1]
            s.clips[i].filter.adjustments.saturation = v[2]
        }
    }

    // MARK: BGM

    struct Music: Codable, Equatable {
        var enabled: Bool
        var volume: Float

        init(_ source: ProjectSnapshot) {
            let extra = source.narration.first { $0.isMusic }
            let main = source.audio.bgmURL != nil
            enabled = main || extra != nil

            let raw = main
                ? source.audio.bgmVolume
                : (extra?.volume ?? source.audio.bgmVolume)

            volume = raw.isFinite ? min(max(raw, 0), 1) : 0.5
        }
    }

    // MARK: 色の傾向

    struct Tone: Codable, Equatable {
        var look: String
        var amount: Double

        var preset: String
        var intensity: Double

        var brightness: Double
        var contrast: Double
        var saturation: Double
        var temperature: Double

        init(_ s: ProjectSnapshot) {
            look = s.documentary.look.rawValue
            amount = s.documentary.lookIntensity

            // 無音カットなどで細かく分かれた作品でも、
            // 代表となるクリップの設定を 1 組だけ保存する。
            let filter = s.clips.max {
                $0.outputDuration < $1.outputDuration
            }?.filter ?? FilterSettings()

            // LUT 使用中の preset は、画面に出ていない可能性がある。
            preset = filter.lutFileName == nil
                ? filter.preset.rawValue
                : FilterPreset.none.rawValue

            intensity = filter.intensity
            brightness = filter.adjustments.brightness
            contrast = filter.adjustments.contrast
            saturation = filter.adjustments.saturation
            temperature = filter.adjustments.temperature
        }

        func apply(to s: inout ProjectSnapshot) {
            s.documentary.look = LookPreset(rawValue: look) ?? .none
            s.documentary.lookIntensity = amount

            for i in s.clips.indices {
                s.clips[i].filter.preset =
                FilterPreset(rawValue: preset) ?? .none
                s.clips[i].filter.intensity = intensity

                s.clips[i].filter.adjustments.brightness = brightness
                s.clips[i].filter.adjustments.contrast = contrast
                s.clips[i].filter.adjustments.saturation = saturation
                s.clips[i].filter.adjustments.temperature = temperature
            }
        }
    }

    // MARK: おまかせ編集の設定

    static func clean(
        _ original: AutoEditSettings?,
        music: Bool
    ) -> AutoEditSettings {
        var value = original ?? AutoEditSettings()

        if original == nil {
            // 手で編集した作品には前回のおまかせ編集の情報がない。
            value.automaticLength = true
        }

        // 前の作品のタイトルや、元の素材に対する場面指定は使わない。
        value.titleText = ""
        value.planHints = nil
        value.wantsMusic = music

        return value
    }

    // MARK: 型の作成

    init(
        source: ProjectSnapshot,
        name: String,
        selected: SavedTextStyle? = nil
    ) {
        id = UUID()
        self.name = name
        createdAt = Date()
        aspect = source.canvas.aspect.rawValue

        // 翻訳の表示方法は新しい作品の言語設定を優先する。
        var design = source.subtitleStyle
        design.displayMode = .original
        subtitle = StoredSubtitleStyle(design)

        if let selected {
            // 元のマイスタイルの名前、ID、参照を引き継がない。
            text = StoredSavedTextStyle(
                SavedTextStyle(
                    id: UUID(),
                    name: "",
                    look: selected.look,
                    createdAt: Date()
                )
            )
        } else if let first = source.textClips.min(
            by: { $0.start < $1.start }
        ) {
            text = StoredSavedTextStyle(
                SavedTextStyle(
                    id: UUID(),
                    name: "",
                    look: TextLook(from: first),
                    createdAt: Date()
                )
            )
        } else {
            text = nil
        }

        let audio = Music(source)
        music = audio
        color = Tone(source)

        settings = Self.clean(
            source.autoEditReport?.recipe?.settings,
            music: audio.enabled
        )

        export = VideoPatternExport(source.canvas)
    }

    var ratio: CanvasAspect {
        CanvasAspect(rawValue: aspect) ?? .original
    }

    var textLook: TextLook? {
        text?.value.look
    }

    // 新しく取り込んだ素材用。
    // 既存作品の内容を直接上書きする用途では使わない。
    func prepareNewMaterial(_ s: inout ProjectSnapshot) {
        s.canvas.aspect = ratio

        let mode = s.subtitleStyle.displayMode
        s.subtitleStyle = subtitle.value
        s.subtitleStyle.displayMode = mode

        applyReferenceTone(&s)
        if captionOnly != true {
            color.apply(to: &s)
            s.audio.bgmVolume = music.volume
        }
    }

    // おまかせ編集で使用する設定。
    // 新しい作品の素材を優先し、前の作品の場面指定を持ち込まない。
    func settingsForNewMaterial() -> AutoEditSettings {
        var value = Self.clean(settings, music: music.enabled)

        if captionOnly == true {
            // 読み取っていない色や音楽は、新しい素材に合わせる。
            value.wantsMusic = referenceMusic.map { $0 > 0 }
            value.applyLook = !customTone
            if let pace = referencePace.flatMap({ AutoEditPace(rawValue:$0) }) {
                value.pace = pace
            }
        } else {
            // 型の色を使う。おまかせ編集による二重の色変更を防ぐ。
            value.applyLook = false
        }

        return value
    }

    // おまかせ編集が曲を選んだあとに音量を反映する。
    // BGM の有無に関する今回の明示的な指定は呼び出し側で優先する。
    func applyMusicVolume(to s: inout ProjectSnapshot) {
        if s.audio.bgmURL != nil {
            s.audio.bgmVolume = music.volume
        }

        for i in s.narration.indices where s.narration[i].isMusic {
            s.narration[i].volume = music.volume
        }
    }

    // MARK: 保存数

    static func limit(for tier: PlanTier) -> Int? {
        switch tier {
            case .free:
            return 1
            case .standard:
            return 5
            case .pro:
            return nil
        }
    }

    static func canAdd(count: Int, tier: PlanTier) -> Bool {
        guard let limit = limit(for: tier) else { return true }
        return count < limit
    }

    static func validName(_ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return (1...48).contains(value.count) ? value : nil
    }

    static func suggestedName(existing: [VideoPattern]) -> String {
        let names = Set(existing.map(\.name))
        var number = 1

        while names.contains(String(localized: "いつもの編集 \(number)")) {
            number += 1
        }

        return String(localized: "いつもの編集 \(number)")
    }
}

// MARK: - 型の保存
//
// Application Support/VideoPatterns/v1.json に保存。
// 保存成功後にだけ画面の一覧を変更する。
// 読み込みに失敗したファイルを空のデータで上書きしない。

@MainActor
@Observable
final class VideoPatternStore {
    static let shared = VideoPatternStore()

    enum Failure: Error {
        case full
        case invalid
        case unreadable
        case missing
    }

    private(set) var items: [VideoPattern] = []
    private(set) var unavailable = false

    private let file: URL

    init(
        file: URL = URL.applicationSupportDirectory
            .appendingPathComponent("VideoPatterns", isDirectory: true)
            .appendingPathComponent("v1.json")
    ) {
        self.file = file
        reload()
    }

    func reload() {
        do {
            let data = try Data(contentsOf: file)
            let loaded = try JSONDecoder().decode(
                [VideoPattern].self,
                from: data
            )

            guard Set(loaded.map(\.id)).count == loaded.count else {
                unavailable = true
                return
            }

            items = loaded
            unavailable = false
        } catch let error as CocoaError
        where error.code == .fileReadNoSuchFile {
            items = []
            unavailable = false
        } catch {
            unavailable = true
        }
    }

    func item(id: UUID) -> VideoPattern? {
        items.first { $0.id == id }
    }

    private func commit(_ next: [VideoPattern]) throws {
        guard !unavailable else { throw Failure.unreadable }

        let dir = file.deletingLastPathComponent()

        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true
        )

        let data = try JSONEncoder().encode(next)

        try data.write(
            to: file,
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )

        items = next
    }

    func add(_ item: VideoPattern, tier: PlanTier) throws {
        guard !unavailable else { throw Failure.unreadable }

        guard let name = VideoPattern.validName(item.name),
        !items.contains(where: { $0.id == item.id }) else {
            throw Failure.invalid
        }

        guard VideoPattern.canAdd(count: items.count, tier: tier) else {
            throw Failure.full
        }

        var copy = item
        copy.name = name

        try commit([copy] + items)
    }

    func rename(_ id: UUID, to raw: String) throws {
        guard let name = VideoPattern.validName(raw) else {
            throw Failure.invalid
        }

        guard let index = items.firstIndex(where: { $0.id == id }) else {
            throw Failure.missing
        }

        var next = items
        next[index].name = name

        try commit(next)
    }

    // 保存済みの型の中身を差し替える(名前と作成日は変えない)。
    func replace(_ item: VideoPattern) throws {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else {
            throw Failure.missing
        }

        var next = items
        var copy = item
        copy.name = items[index].name
        next[index] = copy

        try commit(next)
    }

    func remove(_ id: UUID) throws {
        guard let removed = items.first(where: { $0.id == id }) else {
            throw Failure.missing
        }

        try commit(items.filter { $0.id != id })
        if let song = removed.song { VideoPatternMusic.remove(song) }
        VideoPatternHistory.remove(patternID: id)
    }
}
