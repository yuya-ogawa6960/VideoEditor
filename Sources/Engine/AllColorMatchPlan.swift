import Foundation
import UIKit

/// V1 全体の色合わせ。
/// 組分けと反映は画面・履歴・画像の読み込みに依存しない。
struct AllColorMatchPlan {

    /// 同じ素材、かつ書き換えない色設定がすべて同じものをまとめる。
    /// FilterSettings は Equatable なので、等価判定は全項目に任せる。
    struct Key: Hashable {
        let url: URL
        let stillImageURL: URL?
        let settings: FilterSettings
        /// nil は組全体。同じ素材でも場面の色がちがうクリップには、そのクリップだけの値を付ける
        /// (1 本で撮った動画の、屋外の所と屋内の所など)
        let only: UUID?

        init(_ clip: Clip, only: UUID? = nil) {
            url = clip.url
            stillImageURL = clip.stillImageURL
            settings = ClipColorSample.withoutMatchedAdjustments(clip.filter)
            self.only = only
        }

        static func == (lhs: Key, rhs: Key) -> Bool {
            lhs.url == rhs.url
                && lhs.stillImageURL == rhs.stillImageURL
                && lhs.settings == rhs.settings
                && lhs.only == rhs.only
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(url)
            hasher.combine(stillImageURL)
            hasher.combine(only)
            hasher.combine(settings.preset.rawValue)
            hasher.combine(settings.intensity)
            hasher.combine(settings.lutFileName)
            hasher.combine(settings.lutIntensity)

            let a = settings.adjustments
            hasher.combine(a.exposure)
            hasher.combine(a.highlights)
            hasher.combine(a.shadows)
            hasher.combine(a.sharpness)

            for band in settings.hsl.bands {
                hasher.combine(band.hue)
                hasher.combine(band.saturation)
                hasher.combine(band.luminance)
            }
        }
    }

    struct Group {
        let key: Key
        var representative: Clip
        var ids: [UUID]
    }

    /// 書き込みを許す項目を型でも4つに限定する。
    struct Values: Equatable {
        let brightness: Double
        let contrast: Double
        let saturation: Double
        let temperature: Double

        init(_ adjustments: ColorAdjustments) {
            brightness = adjustments.brightness
            contrast = adjustments.contrast
            saturation = adjustments.saturation
            temperature = adjustments.temperature
        }

        func writing(to settings: FilterSettings) -> FilterSettings {
            var result = settings
            result.adjustments.brightness = brightness
            result.adjustments.contrast = contrast
            result.adjustments.saturation = saturation
            result.adjustments.temperature = temperature
            return result
        }
    }

    struct Result {
        let clips: [Clip]
        let changedCount: Int
        let matchedCount: Int
        let skippedCount: Int
        let editedCount: Int
        var unchangedCount: Int { matchedCount - changedCount }
        var unreadableCount: Int { skippedCount - editedCount }

        var summary: String {
            var text = String(localized: "変更\(changedCount)本・変更不要\(unchangedCount)本\n読み取り失敗\(unreadableCount)本")
            if editedCount > 0 {
                text += String(localized: "・途中で編集したため除外\(editedCount)本")
            }
            return text
        }
    }

    typealias Measurements = [Key: Values]

    let reference: Clip
    let referenceKey: Key
    let groups: [Group]
    private let originals: [UUID: Clip]

    /// 同じ長さなら、タイムラインで先に出たクリップを代表にする。
    /// 速度変更後の再生時間ではなく、素材の使用範囲の長さで比べる。
    init?(clips: [Clip], referenceID: UUID) {
        guard clips.count >= 2,
        let reference = clips.first(where: { $0.id == referenceID }) else {
            return nil
        }

        var originals: [UUID: Clip] = [:]
        var positions: [Key: Int] = [:]
        var groups: [Group] = []

        for clip in clips {
            // 壊れた作品に同じ ID が含まれても別の部品に書かない。
            guard originals[clip.id] == nil else { return nil }
            originals[clip.id] = clip

            let key = Key(clip)
            if let index = positions[key] {
                groups[index].ids.append(clip.id)
                if clip.trimmedDuration > groups[index].representative.trimmedDuration {
                    groups[index].representative = clip
                }
            } else {
                positions[key] = groups.count
                groups.append(Group(
                        key: key,
                        representative: clip,
                        ids: [clip.id]
                    ))
            }
        }

        self.reference = reference
        self.referenceKey = Key(reference)
        self.groups = groups
        self.originals = originals
    }

    /// お手本と同じ組は、お手本の4項目をそのまま写す(場面の色がちがうクリップだけは、測って合わせる。measure)。
    var groupsToMeasure: [Group] {
        groups.filter { $0.key != referenceKey }
    }

    // MARK: 同じ素材の中の場面

    /// 同じ組の中で、素材の中の時刻が近いクリップ。1 つにつき 1 コマだけ測る。
    struct Section {
        var representative: Clip
        var ids: [UUID]
    }

    /// 測るコマの数の目安。細かく切った長い動画でも、待つ時間が延びすぎないように。
    static let maxReads = 60

    private static func middle(_ clip: Clip) -> Double {
        (clip.startTime + clip.endTime) / 2
    }

    /// 組ごとの測る場面。base(組の代表。お手本の組ではお手本)が入っている場面は、base を測る。
    func sectionsToMeasure() -> [[Section]] {
        var width = 2.0
        while true {
            let found = groups.map { sections(of: $0, width: width) }
            let count = found.reduce(0) { $0 + $1.count }
            if count <= max(Self.maxReads, groups.count) || width > 100_000 { return found }
            width *= 2
        }
    }

    /// 組の代表(お手本の組ではお手本)
    private func baseClip(of group: Group) -> Clip {
        group.key == referenceKey ? reference : group.representative
    }

    private func sections(of group: Group, width: Double) -> [Section] {
        let base = baseClip(of: group)
        // 写真はどのクリップも同じ絵
        guard group.key.stillImageURL == nil else {
            return [Section(representative: base, ids: group.ids)]
        }
        let clips = group.ids.compactMap { originals[$0] }.sorted { Self.middle($0) < Self.middle($1) }
        var found: [Section] = []
        var start = 0.0
        for clip in clips {
            if var last = found.last, Self.middle(clip) - start <= width {
                last.ids.append(clip.id)
                if clip.id == base.id
                    || (last.representative.id != base.id && clip.trimmedDuration > last.representative.trimmedDuration) {
                    last.representative = clip
                }
                found[found.count - 1] = last
            } else {
                start = Self.middle(clip)
                found.append(Section(representative: clip, ids: [clip.id]))
            }
        }
        return found
    }

    /// 同じ値でそろえてよいくらい似た色か。人の動きや画角のちがいでは分けず、場所や明かりが変わったときだけ分ける
    /// (少しの差で値を変えると、同じ場面のカットごとに色がちらつく)。
    static func looksAlike(_ a: ScopeAnalyzer.ColorStatistics, _ b: ScopeAnalyzer.ColorStatistics) -> Bool {
        abs(a.meanLuma - b.meanLuma) < 0.12
            && abs(a.warmth - b.warmth) < 0.07
            && abs(a.meanSaturation - b.meanSaturation) < 0.15
    }

    /// 色合わせの途中でお手本が交換・編集されていないか。
    func referenceIsCurrent(in clips: [Clip]) -> Bool {
        guard let current = clips.first(where: { $0.id == reference.id }) else {
            return false
        }
        return Self.sameInput(current, reference)
    }

    /// 測定と色の反映に関係する項目だけを照合する。
    /// 音量変更など、無関係な変更は反映時にそのまま残す。
    private static func sameInput(_ a: Clip, _ b: Clip) -> Bool {
        a.id == b.id
            && a.url == b.url
            && a.stillImageURL == b.stillImageURL
            && a.startTime == b.startTime
            && a.endTime == b.endTime
            && a.filter == b.filter
    }

    /// 最新のクリップ配列から結果を作る。
    /// 古い配列を戻さない。削除済みのクリップを復活させない。
    /// 読み取れなかった組は measurements に入っていない。
    func applying(
        _ measurements: Measurements,
        to current: [Clip]
    ) -> Result? {
        guard referenceIsCurrent(in: current) else { return nil }

        var seen = Set<UUID>()
        var clips = current
        var changed = 0
        var matched = 0
        var skipped = 0
        var edited = 0

        let referenceValues = Values(reference.filter.adjustments)

        for index in clips.indices {
            let clip = clips[index]

            guard seen.insert(clip.id).inserted else { return nil }
            guard clip.id != reference.id else { continue }

            // 測定開始後に追加されたクリップには書かない。
            guard let old = originals[clip.id] else { continue }

            // 途中で差し替え・トリミング・色変更されたものを守る。
            guard Self.sameInput(clip, old) else {
                edited += 1
                skipped += 1
                continue
            }

            let key = Key(old)
            let values: Values

            if let own = measurements[Key(old, only: old.id)] {
                values = own
            } else if key == referenceKey {
                values = referenceValues
            } else if let measured = measurements[key] {
                values = measured
            } else {
                skipped += 1
                continue
            }

            matched += 1
            let updated = values.writing(to: clip.filter)

            guard updated != clip.filter else { continue }
            clips[index].filter = updated
            changed += 1
        }

        return Result(
            clips: clips,
            changedCount: changed,
            matchedCount: matched,
            skippedCount: skipped,
            editedCount: edited
        )
    }

    /// FilterEngine.suggestedAdjustments(toMatch:from:) と同じ計算。
    /// お手本の統計を組ごとに計算し直さず、読み取り失敗も区別する。
    static func suggestedValues(
        reference: ScopeAnalyzer.ColorStatistics,
        source: ScopeAnalyzer.ColorStatistics
    ) -> Values {
        func rounded(_ value: Double, _ low: Double, _ high: Double) -> Double {
            (min(max(value, low), high) * 100).rounded() / 100
        }

        var a = ColorAdjustments()
        a.brightness = rounded(
            Double(reference.meanLuma - source.meanLuma) * 0.9,
            -0.5, 0.5
        )
        a.contrast = rounded(
            Double(reference.lumaStdDev) / max(Double(source.lumaStdDev), 0.02),
            0.7, 1.4
        )
        a.saturation = rounded(
            Double(reference.meanSaturation) / max(Double(source.meanSaturation), 0.02),
            0.5, 1.6
        )
        a.temperature = rounded(
            Double(reference.warmth - source.warmth) * 3.0,
            -1, 1
        )
        return Values(a)
    }

    /// nil はキャンセル・復元などにより結果を破棄する場合。
    /// 空の辞書は測定不要、または全組の読み取り失敗。
    /// 読み取りを差し替えられるので、動画ファイルなしでも検査できる。
    @MainActor
    func measure(
        read: (Clip, FilterSettings) async -> ScopeAnalyzer.ColorStatistics?,
        isCurrent: () -> Bool,
        progress: (Double) -> Void
    ) async -> Measurements? {
        guard !Task.isCancelled, isCurrent() else { return nil }

        // お手本の組は、場面が1つだけなら測らない(お手本の値を写すだけ)。
        let targets = zip(groups, sectionsToMeasure()).filter { group, sections in
            group.key != referenceKey || sections.count > 1
        }
        var measured: Measurements = [:]

        guard !targets.isEmpty else {
            progress(1)
            return measured
        }

        let total = Double(targets.reduce(1) { $0 + $1.1.count })
        var done = 1.0
        progress(0)

        // お手本は選択されたクリップそのもの。
        // 今の4項目も含め、見えている色を1回だけ測る。
        let referenceStats = await read(reference, reference.filter)
        guard !Task.isCancelled, isCurrent() else { return nil }
        progress(1 / total)

        guard let referenceStats else {
            // 他の組は測れない。同じ組への直接コピーは可能。
            progress(1)
            return measured
        }

        for (group, sections) in targets {
            let base = baseClip(of: group)
            var stats: [ScopeAnalyzer.ColorStatistics?] = []

            for section in sections {
                guard !Task.isCancelled, isCurrent() else { return nil }

                if section.representative.id == reference.id, reference.filter == group.key.settings {
                    // 4項目が初期値のお手本は、もう測ってある。
                    stats.append(referenceStats)
                } else {
                    stats.append(await read(section.representative, group.key.settings))
                }

                guard !Task.isCancelled, isCurrent() else { return nil }
                done += 1
                progress(done / total)
                await Task.yield()
            }

            // 場面の色が似ているものを同じ値にする。先頭は組の代表の場面。
            var looks: [(stats: ScopeAnalyzer.ColorStatistics, values: Values)] = []
            if let index = sections.firstIndex(where: { $0.ids.contains(base.id) }), let baseStats = stats[index] {
                let values = Self.suggestedValues(reference: referenceStats, source: baseStats)
                looks.append((baseStats, values))
                if group.key != referenceKey { measured[group.key] = values }
            }
            let hasBase = !looks.isEmpty

            for (section, source) in zip(sections, stats) {
                guard let source else { continue }
                let index: Int
                if let found = looks.firstIndex(where: { Self.looksAlike($0.stats, source) }) {
                    index = found
                } else {
                    looks.append((source, Self.suggestedValues(reference: referenceStats, source: source)))
                    index = looks.count - 1
                }
                if hasBase, index == 0 { continue }
                for id in section.ids {
                    guard let clip = originals[id] else { continue }
                    measured[Key(clip, only: id)] = looks[index].values
                }
            }
        }

        guard !Task.isCancelled, isCurrent() else { return nil }
        return measured
    }

    /// 反映直前の最後の確認から履歴記録・代入まで待ち時間を挟まない。
    /// 測定中は EditorProject を一切変更しない。
    @MainActor
    func commit(
        _ measurements: Measurements,
        project: EditorProject,
        history: EditorHistory,
        restoreCountAtStart: Int
    ) -> Result? {
        guard !Task.isCancelled,
        project.restoreCount == restoreCountAtStart,
        let result = applying(measurements, to: project.clips) else {
            return nil
        }

        guard result.changedCount > 0 else { return result }

        history.record(project)
        project.clips = result.clips
        return result
    }
}

/// 画像の読み取りと色の計算は画面の処理から分離する。
/// 同時に何本も動画を開かず、1組ずつ処理する。
actor AllColorMatchReader {

    func read(
        _ clip: Clip,
        settings: FilterSettings
    ) async -> ScopeAnalyzer.ColorStatistics? {
        guard !Task.isCancelled else { return nil }

        // ClipColorSample.image の古いサムネイルへの代替を使わない。
        // 素材の読み取りに失敗したら、その組を飛ばす。
        var sample = clip
        sample.thumbnail = nil

        guard let base = await ClipColorSample.image(for: sample),
        !Task.isCancelled else {
            return nil
        }

        // 指定された LUT が読めない状態で別の色を測らない。
        if let name = settings.lutFileName, settings.lutIntensity > 0 {
            try? await FilterLUT.prepare([name], required: false)
            guard FilterLUT.fileCube(named: name) != nil else { return nil }
        }

        guard !Task.isCancelled else { return nil }

        let image: UIImage
        if settings.isIdentity {
            image = base
        } else {
            guard let rendered = FilterEngine.preview(base, settings: settings) else {
                return nil
            }
            image = rendered
        }

        guard !Task.isCancelled,
        let cg = ScopeAnalyzer.cgImage(from: image),
        let stats = ScopeAnalyzer.colorStatistics(cg),
        stats.meanLuma.isFinite,
        stats.lumaStdDev.isFinite,
        stats.meanSaturation.isFinite,
        stats.warmth.isFinite else {
            return nil
        }

        return stats
    }
}
