import Foundation

struct PatternPreferences: Codable, Equatable {
    var size: Double?
    var position: String?
    var x: Double?
    var y: Double?
    var color: String?
    var background: Bool?
    var template: String?
    var volume: Double?
    var music: Bool?
    var pace: String?
    var length: Double?
    var keepSilence: Bool?
    var keepRetakes: Bool?

    enum Field: String, CaseIterable, Identifiable {
        case size, position, design, volume, music, pace, length, silence, retakes
        var id: String { rawValue }
    }

    static func often(_ matches: Int, _ count: Int) -> Bool {
        matches >= 3 && matches * 5 >= count * 3
    }

    static func proposed(_ records: [VideoPatternChange]) -> PatternPreferences {
        var ids = Set<UUID>()
        let recent = Array(records.filter { ids.insert($0.projectID).inserted }.prefix(5))
        var result = PatternPreferences()
        func numeric(_ field:String,_ path:KeyPath<VideoPatternObservation,Double>,
            tolerance:Double) -> Double? {
            for r in recent where r.changedFields.contains(field) {
                let v = r.after[keyPath:path]
                let group = recent.filter {
                    $0.changedFields.contains(field) && abs($0.after[keyPath:path]-v) <= tolerance &&
                    ($0.after[keyPath:path] > $0.before[keyPath:path]) ==
                    (v > r.before[keyPath:path])
                }
                if often(group.count,recent.count) {
                    return ReferenceCaptionRules.median(group.map { $0.after[keyPath:path] })
                }
            }
            return nil
        }
        result.size = numeric("subtitleSize",\.subtitleSize,tolerance:0.005)
        result.volume = numeric("musicVolume",\.musicVolume,tolerance:0.04)
        if let d = numeric("duration",\.duration,tolerance:2), d >= 5 { result.length = d }
        for r in recent {
            let v = r.after
            func agrees(_ key:String,_ test:(VideoPatternObservation)->Bool) -> Bool {
                often(recent.filter { $0.changedFields.contains(key) && test($0.after) }.count,recent.count)
            }
            if agrees("subtitlePosition",{
                    $0.subtitlePosition == v.subtitlePosition &&
                    abs($0.subtitleX-v.subtitleX) < 0.03 && abs($0.subtitleY-v.subtitleY) < 0.03
                }) {
                result.position = v.subtitlePosition
                result.x = v.subtitleX
                result.y = v.subtitleY
            }
            if agrees("subtitleDesign",{
                    $0.subtitleColor == v.subtitleColor && $0.subtitleBackground == v.subtitleBackground &&
                    $0.subtitleTemplate == v.subtitleTemplate
                }) {
                result.color = v.subtitleColor
                result.background = v.subtitleBackground
                result.template = v.subtitleTemplate
            }
            if agrees("musicEnabled",{ $0.musicEnabled == v.musicEnabled }) { result.music = v.musicEnabled }
            if agrees("pace",{ $0.pace == v.pace }) { result.pace = v.pace }
        }
        func restored(_ kind:String) -> Bool {
            let eligible = recent.filter { $0.cutKinds.contains(kind) }
            return often(eligible.filter { $0.restoredKinds.contains(kind) }.count,eligible.count)
        }
        if restored("silence") { result.keepSilence = true }
        if restored("retake") { result.keepRetakes = true }
        return result
    }

    var fields: [Field] {
        Field.allCases.filter { field in
            switch field {
                case .size: return size != nil
                case .position: return position != nil
                case .design: return color != nil
                case .volume: return volume != nil
                case .music: return music != nil
                case .pace: return pace != nil
                case .length: return length != nil
                case .silence: return keepSilence == true
                case .retakes: return keepRetakes == true
            }
        }
    }

    func label(_ field:Field) -> String {
        switch field {
            case .size: return String(localized:"字幕の大きさを \(Int(((size ?? 0)*1000).rounded())) にする")
            case .position: return String(localized:"最近の字幕位置を使う")
            case .design: return String(localized:"最近の字幕の色・背景・デザインを使う")
            case .volume: return String(localized:"BGMを \(Int(((volume ?? 0)*100).rounded()))% にする")
            case .music: return music == true ? String(localized:"BGMを付ける") : String(localized:"BGMを付けない")
            case .pace: return pace == "fast" ? String(localized:"テンポを速める") :
            (pace == "slow" ? String(localized:"ゆったりにする") : String(localized:"標準のテンポにする"))
            case .length: return String(localized:"長さを約 \(Int((length ?? 0).rounded())) 秒にする")
            case .silence: return String(localized:"無言の自動カットをオフにする")
            case .retakes: return String(localized:"言い直しの自動カットをオフにする")
        }
    }

    mutating func accept(_ value:Self, fields:Set<Field>) {
        for field in fields {
            switch field {
                case .size: size = value.size
                case .position: position = value.position; x = value.x; y = value.y
                case .design: color = value.color; background = value.background; template = value.template
                case .volume: volume = value.volume
                case .music: music = value.music
                case .pace: pace = value.pace
                case .length: length = value.length
                case .silence: keepSilence = value.keepSilence
                case .retakes: keepRetakes = value.keepRetakes
            }
        }
    }

    /// この項目が、もう同じ値で入っているか(採用済みと同じ提案を何度も出さないため)
    func holds(_ value: Self, field: Field) -> Bool {
        switch field {
            case .size: return size != nil && size == value.size
            case .position: return position != nil && position == value.position && x == value.x && y == value.y
            case .design: return color != nil && color == value.color &&
                background == value.background && template == value.template
            case .volume: return volume != nil && volume == value.volume
            case .music: return music != nil && music == value.music
            case .pace: return pace != nil && pace == value.pace
            case .length: return length != nil && length == value.length
            case .silence: return keepSilence == true && value.keepSilence == true
            case .retakes: return keepRetakes == true && value.keepRetakes == true
        }
    }

    func apply(_ s: inout AutoEditSettings) {
        if let music { s.wantsMusic = music }
        if let pace, let value = AutoEditPace(rawValue:pace) { s.pace = value }
        if let length, length >= 5 { s.automaticLength = false; s.targetDuration = length.rounded() }
        if keepSilence == true { s.cutNonSpeech = false }
        if keepRetakes == true { s.cutRetakes = false }
    }

    func design(_ s: inout ProjectSnapshot) {
        if let size { s.subtitleStyle.sizeRatio = CGFloat(size) }
        if let position, let p = SubtitlePosition(rawValue:position) {
            s.subtitleStyle.position = p
            s.subtitleStyle.offsetX = x ?? 0
            s.subtitleStyle.offsetY = y ?? 0
        }
        if let color, let c = SubtitleColor(rawValue:color) { s.subtitleStyle.color = c }
        if let background { s.subtitleStyle.hasBackground = background }
        if let template, let t = CaptionTemplate(rawValue:template) { s.subtitleStyle.template = t }
    }

    func sound(_ s: inout ProjectSnapshot) {
        guard let volume else { return }
        if s.audio.bgmURL != nil { s.audio.bgmVolume = Float(volume) }
        for i in s.narration.indices where s.narration[i].isMusic {
            s.narration[i].volume = Float(volume)
        }
    }
}

struct PatternChoice: Codable {
    var accepted = PatternPreferences()
    var enabled = true
    var seen: [UUID] = []
    // Optional for compatibility with already saved choices.
    var pauses: [String: Pause]?
    struct Pause: Codable {
        var refusals = 0
        var until: Date?
        var stopped = false
        var reversals = 0
        var lastProject: UUID?
        /// lastProject を数える前の reversals(同じプロジェクトを書き出し直したとき、最新の結果で数え直すため)
        var priorReversals: Int?
    }

    mutating func feedback(_ fields: Set<PatternPreferences.Field>, accept: Bool,
                           stop: Bool = false, now: Date = Date()) {
        var map = pauses ?? [:]
        for f in fields {
            if accept { map[f.rawValue] = nil; continue }
            var p = map[f.rawValue] ?? Pause()
            p.refusals += 1
            if p.refusals >= 2 { p.until = now.addingTimeInterval(30 * 86400) }
            p.stopped = stop || p.refusals >= 3
            map[f.rawValue] = p
        }
        pauses = map
    }

    func allows(_ field: PatternPreferences.Field, now: Date) -> Bool {
        guard let p = pauses?[field.rawValue] else { return true }
        return !p.stopped && (p.until ?? .distantPast) <= now
    }

    // Treat only reversals from an accepted starting value as evidence.
    mutating func observe(_ item: VideoPatternChange) {
        guard enabled else { return }
        let start = item.before
        let keys: [PatternPreferences.Field: String] = [
            .size:"subtitleSize", .position:"subtitlePosition", .design:"subtitleDesign",
            .music:"musicEnabled", .volume:"musicVolume", .pace:"pace", .length:"duration"
        ]
        var map = pauses ?? [:]
        for f in accepted.fields {
            var p = map[f.rawValue] ?? Pause()
            if p.lastProject == item.projectID {
                // 同じプロジェクトの書き出し直し: 前回の数え分を取り消して、最新の結果で数え直す
                guard let prior = p.priorReversals else { continue }
                p.reversals = prior
            }
            let matched: Bool
            switch f {
            case .size: matched = accepted.size == start.subtitleSize
            case .position: matched = accepted.position == start.subtitlePosition &&
                accepted.x == start.subtitleX && accepted.y == start.subtitleY
            case .design: matched = accepted.color == start.subtitleColor &&
                accepted.background == start.subtitleBackground && accepted.template == start.subtitleTemplate
            case .music: matched = accepted.music == start.musicEnabled
            case .volume: matched = start.musicEnabled && abs((accepted.volume ?? -1) - start.musicVolume) < 0.001
            case .pace: matched = accepted.pace == start.pace
            case .length: matched = abs((accepted.length ?? -100) - start.duration) < 1
            case .silence, .retakes: matched = false
            }
            guard matched, let key = keys[f] else { continue }
            p.lastProject = item.projectID
            p.priorReversals = p.reversals
            p.reversals = item.changedFields.contains(key) ? p.reversals + 1 : 0
            if p.reversals >= 2 {
                accepted.accept(PatternPreferences(), fields: [f])
                p.stopped = true
            }
            map[f.rawValue] = p
        }
        pauses = map
    }
    private static func key(_ id:UUID) -> String { "vm.pattern.choice.v1." + id.uuidString }

    static func read(_ id:UUID, defaults:UserDefaults = .standard) -> Self {
        guard let data = defaults.data(forKey:key(id)),
        let value = try? JSONDecoder().decode(Self.self,from:data) else { return Self() }
        return value
    }

    func save(_ id:UUID, defaults:UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data,forKey:Self.key(id)) }
    }

    static func remove(_ id:UUID, defaults:UserDefaults = .standard) {
        defaults.removeObject(forKey:key(id))
    }

    func suggestion(_ history:[VideoPatternChange]) -> PatternPreferences {
        guard enabled else { return PatternPreferences() }
        let latest = Array(history.prefix(5))
        guard seen.isEmpty || (latest.count == 5 && Set(seen).isDisjoint(with:latest.map(\.projectID))) else {
            return PatternPreferences()
        }
        let proposal = PatternPreferences.proposed(latest)
        var filtered = PatternPreferences()
        // 停止中の項目と、もう同じ値で採用した項目は出さない
        let now = Date()
        filtered.accept(proposal, fields: Set(proposal.fields.filter {
            allows($0, now: now) && !accepted.holds(proposal, field: $0)
        }))
        return filtered
    }
}

// MARK: - おまかせ編集の確認画面で出す提案
//
// 1 回に出すのは 2 項目まで。残りは「私の編集の好み」の画面に出る。
// カットや長さなど、毎回の手直しが大きい項目を先に出す。

extension PatternChoice {
    static let offerOrder: [PatternPreferences.Field] = [
        .silence, .retakes, .length, .pace, .music, .volume, .size, .position, .design
    ]

    static func shortOffer(
        _ suggestion: PatternPreferences,
        limit: Int = 2
    ) -> [PatternPreferences.Field] {
        let available = Set(suggestion.fields)
        return Array(offerOrder.filter { available.contains($0) }.prefix(max(0, limit)))
    }

    /// 提案への答えを記録する。採用したら、その項目だけを返す(今回の設定にすぐ反映するため)。
    @discardableResult
    mutating func answer(
        _ suggestion: PatternPreferences,
        fields: [PatternPreferences.Field],
        accept: Bool,
        history: [VideoPatternChange],
        now: Date = Date()
    ) -> PatternPreferences {
        let chosen = Set(fields)
        var taken = PatternPreferences()
        guard !chosen.isEmpty else { return taken }

        feedback(chosen, accept: accept, now: now)

        if accept {
            accepted.accept(suggestion, fields: chosen)
            taken.accept(suggestion, fields: chosen)
        }

        // 見送ったとき、または出せる提案が残っていないときは、
        // 新しい作品がたまるまで同じ提案を出さない。
        let rest = Set(suggestion.fields).subtracting(chosen)
        if !accept || rest.isEmpty {
            seen = history.prefix(5).map(\.projectID)
        }

        return taken
    }

    /// 採用済みの好みを、完成後のお知らせ 1 行にする。無ければ nil。
    /// music: 今回 BGM を付けたか。付けていない回は、BGM の音量・有無の好みを「反映した」と言わない。
    static func appliedNote(_ accepted: PatternPreferences, music: Bool = true, limit: Int = 3) -> String? {
        let labels = accepted.fields
            .filter { music || ($0 != .volume && $0 != .music) }
            .map { accepted.label($0) }
        guard !labels.isEmpty else { return nil }

        let shown = labels.prefix(max(1, limit)).joined(separator: String(localized: "、"))
        let rest = labels.count - min(labels.count, max(1, limit))

        return rest > 0
            ? String(localized: "あなたの好みを反映しました: \(shown) ほか \(rest) 件")
            : String(localized: "あなたの好みを反映しました: \(shown)")
    }
}
