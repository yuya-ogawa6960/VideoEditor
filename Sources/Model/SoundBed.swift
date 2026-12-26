import Foundation

// =====================================================================
// BGM のうしろでずっと流す音(泡の音)。「BGM・音量」で入れる・切る。
// 動画の長さが変わっても最後まで鳴るように、置き場所は毎回動画の長さから求める
// (タイムラインに効果音の部品は増やさない。CompositionBuilder がこの clips(...) を音として入れる)。
// =====================================================================

struct SoundBed: Equatable {
    enum Kind: String, CaseIterable {
        case bubbles

        /// 流す同梱の効果音(SFXCatalog の id)
        var soundID: String { "bubble_bed" }

        var displayName: String { String(localized: "泡の音") }

        /// くり返す長さ(秒)。ファイルの長さ(23.87 秒)より少し短くして、終わりの切れ目を出さない
        var length: Double { 23.8 }

        var url: URL? { SFXLibrary.url(forFileName: SFXLibrary.fileName(for: soundID)) }
    }

    /// ふつうの曲(音量 35%)より小さく聞こえる大きさ
    static let defaultVolume: Float = 0.3
    /// くり返しのつなぎ目で重ねる長さ(秒)
    static let overlap = 0.4

    var kind: Kind = .bubbles
    /// 0...1
    var volume: Float = SoundBed.defaultVolume

    init(kind: Kind = .bubbles, volume: Float = SoundBed.defaultVolume) {
        self.kind = kind
        self.volume = volume.isFinite ? min(max(volume, 0), 1) : SoundBed.defaultVolume
    }

    /// 保存データから。知らない種類(新しい版で増えた音)は「なし」として読む
    init?(storedKind: String?, volume: Float?) {
        guard let kind = storedKind.flatMap({ Kind(rawValue: $0) }) else { return nil }
        self.init(kind: kind, volume: volume ?? SoundBed.defaultVolume)
    }

    /// 動画の頭から終わりまで(total 秒)に並べる。つなぎ目は短く重ね、頭と終わりはなめらかに入る・消える
    func clips(total: Double, urlFor: (Kind) -> URL? = { $0.url }) -> [NarrationClip] {
        guard volume > 0.001, total.isFinite, total > 0.2, let url = urlFor(kind) else { return [] }
        var result: [NarrationClip] = []
        var start = 0.0
        while start < total {
            let duration = min(kind.length, total - start)
            let isLast = start + duration >= total - 0.001
            var clip = NarrationClip(url: url, name: kind.displayName, start: start, duration: duration, volume: volume)
            clip.fadeIn = min(start > 0 ? Self.overlap : 0.2, duration / 2)
            clip.fadeOut = min(isLast ? 0.8 : Self.overlap, duration / 2)
            result.append(clip)
            if isLast { break }
            start += kind.length - Self.overlap
        }
        return result
    }
}
