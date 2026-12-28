import Foundation

// =====================================================================
// おまかせ編集の BGM 選び: プロジェクトに曲が無く「BGM なし」と頼まれていないとき、
// 用意された曲(BGMTrackStore。BGMLibrarySection の「使う」と同じ流れ)から 1 曲選んでプロジェクト用にコピーする。
//   1. 一覧を読み直す(通信できなければ前に読めた一覧)
//   2. スタイル・テンポ・外からの方針(planHints.musicMood)に合う雰囲気とテンポの曲を選ぶ。
//      保存済みの曲を少し優先(ダウンロードを待たせない)、大きなファイル(クラシックの録音など)は避ける
//   3. 保存していなければダウンロードし、copyForProject でプロジェクトの素材の置き場所にコピーする
// 選べなかった・ダウンロードできなかったときは nil(呼んだ側は BGM なしで作り、そう伝える)
// =====================================================================

@MainActor
enum AutoEditMusicPicker {

    struct Picked {
        /// プロジェクト用にコピーした曲のファイル
        let url: URL
        /// 保存する曲名(訳す前の名前。project.audio.bgmName)
        let name: String
        /// 一覧にあるテンポ(わからなければ 0)
        let bpm: Double
    }

    /// length: できあがりの目安の長さ(秒)。曲がこれより短いとくり返しになるので少し下げる。
    /// avoiding: いまの曲(「曲を変えて」と頼まれたのに、同じ曲を選ばないように)
    static func pick(settings: AutoEditSettings, length: Double, avoiding present: String? = nil) async throws -> Picked? {
        let store = BGMTrackStore.shared
        await store.loadCatalog()
        try Task.checkCancellation()
        let ranked = rank(store.tracks.filter { $0.name != present }, settings: settings, length: length, downloaded: store.downloaded)
        // 上から順に、使える曲が見つかるまで(ダウンロードに失敗したら次の曲)
        for track in ranked.prefix(4) {
            try Task.checkCancellation()
            if !store.downloaded.contains(track.id) {
                do {
                    try await store.download(track)
                } catch {
                    try Task.checkCancellation()
                    continue
                }
                try Task.checkCancellation()
            }
            guard store.downloaded.contains(track.id) else { continue }
            let url = try store.copyForProject(track)
            return Picked(url: url, name: track.name, bpm: track.bpm)
        }
        return nil
    }

    /// 合う順に並べた曲
    static func rank(_ tracks: [BGMTrack], settings: AutoEditSettings, length: Double,
                     downloaded: Set<String>) -> [BGMTrack] {
        var hinted: BGMMood? = nil
        if let raw = settings.planHints?.musicMood {
            hinted = BGMMood(rawValue: raw)
        }
        var moods = preferredMoods(style: settings.style, pace: settings.pace)
        if let hinted {
            moods.removeAll { $0 == hinted }
            moods.insert(hinted, at: 0)
        }
        // 動画の雰囲気に合いにくい曲(頼まれたときだけ使う)
        let avoided: Set<BGMMood> = [.horror, .tense, .mysterious, .classical, .seasonal, .lifeEvent]
        let wantBPM = preferredBPM(style: settings.style, pace: settings.pace)
        let favourites = Set(settings.planHints?.songs ?? [])
        var scored: [(track: BGMTrack, score: Double)] = []
        for track in tracks {
            guard track.duration >= 15 else { continue }
            let mood = track.moodKind
            if let mood, avoided.contains(mood), mood != hinted, !favourites.contains(track.id) { continue }
            var score = favourites.contains(track.id) ? 5.0 : 0
            if let mood, let rank = moods.firstIndex(of: mood) {
                score += max(0.6, 3.0 - Double(rank) * 0.4)
            }
            if track.bpm > 0 {
                score += max(0, 1 - abs(track.bpm - wantBPM) / 40)
            }
            if length > 0, track.duration < length { score -= 0.5 }
            if downloaded.contains(track.id) { score += 0.6 }
            if let bytes = track.bytes, bytes > 12_000_000 { score -= 0.8 }
            // 毎回同じ曲にならないように、少しだけ揺らす
            score += Double.random(in: 0..<0.3)
            scored.append((track: track, score: score))
        }
        return scored.sorted { $0.score > $1.score }.map { $0.track }
    }

    private static func preferredMoods(style: AutoEditStyle, pace: AutoEditPace) -> [BGMMood] {
        switch style {
        case .short:
            return pace == .slow ? [.stylish, .bright, .natural, .emotional]
                                 : [.energetic, .bright, .dance, .party, .stylish]
        case .vlog:
            switch pace {
            case .fast: return [.bright, .energetic, .stylish, .natural]
            case .normal: return [.bright, .natural, .stylish, .emotional, .slowLiving]
            case .slow: return [.natural, .slowLiving, .calm, .emotional, .stylish]
            }
        case .family:
            return [.bright, .cute, .emotional, .natural]
        case .howto:
            return [.calm, .natural, .stylish, .bright]
        case .documentary:
            return [.emotional, .calm, .natural, .slowLiving]
        }
    }

    private static func preferredBPM(style: AutoEditStyle, pace: AutoEditPace) -> Double {
        var bpm: Double
        switch style {
        case .short: bpm = 120
        case .vlog: bpm = 110
        case .family: bpm = 105
        case .howto: bpm = 100
        case .documentary: bpm = 85
        }
        switch pace {
        case .fast: bpm += 15
        case .normal: break
        case .slow: bpm -= 20
        }
        return bpm
    }
}
