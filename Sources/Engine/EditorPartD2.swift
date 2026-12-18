import UIKit

struct DetachedDelete {
    let before: ProjectSnapshot
    let ids: Set<UUID>
    let multi: Bool
    let version: Int

    static func overlaps(_ s: ProjectSnapshot, ids: Set<UUID>) -> Bool {
        guard !s.clips.isEmpty else { return false }
        let audio = s.narration.filter { $0.track != nil }
        guard !ids.isEmpty, !audio.isEmpty else { return false }
        if s.clips.allSatisfy({ ids.contains($0.id) }) { return true }
        return CompositionBuilder.timelineLayout(for: s).contains { part in
            ids.contains(part.clipID) && audio.contains {
                min(part.end, $0.end) > max(part.start, $0.start)
            }
        }
    }

    var message: String {
        let first = String(localized: "映像だけ削除すると、同じ長さの黒い画面になり、分けた音声と字幕は動きません。映像に付いたままの音声は消えます。")
        let second = ids.count == before.clips.count
            ? String(localized: "音声も一緒に削除すると、すべてのクリップと字幕・テキスト・ナレーションなども消えます。")
            : String(localized: "音声も一緒に削除すると、その区間の音声も切り、後ろを詰めます。")
        return first + "\n\n" + second
    }

    func replacing(with still: Clip) -> [Clip]? {
        guard let url = still.stillImageURL, !ids.isEmpty,
        ids.isSubset(of: Set(before.clips.map(\.id))) else { return nil }
        var clips = before.clips
        for i in clips.indices where ids.contains(clips[i].id) {
            let old = clips[i]
            let seconds = old.outputDuration
            guard seconds.isFinite, seconds > 0 else { return nil }
            var black = Clip(id: old.id, url: url, duration: max(still.duration, seconds),
                naturalSize: still.naturalSize, preferredTransform: .identity,
                hasAudio: false, thumbnail: still.thumbnail,
                name: String(localized: "黒い画面"))
            black.stillImageURL = url
            black.endTime = seconds
            black.transition = old.transition
            black.isMuted = old.isMuted
            clips[i] = black
        }
        return clips
    }
}

struct SongSpot {
    let start: Double
    let duration: Double
    let total: Double
    var fade: Double { min(1, duration / 4) }

    static func find(_ s: ProjectSnapshot, at start: Double, seconds: Double,
        total: Double) -> SongSpot? {
        guard total.isFinite, total > 0, start.isFinite, start >= 0,
        seconds.isFinite, seconds > 0.2,
        total - start >= min(3, total / 2) else { return nil }
        var end = min(total, start + seconds)
        var spans = s.narration.filter { $0.isMusic }.map { ($0.start, $0.end) }
        if s.audio.bgmURL != nil {
            let r = s.audio.bgmRange(total: total)
            if r.end > r.start { spans.append((r.start, r.end)) }
        }
        for (a, b) in spans where b > start {
            if a > start {
                end = min(end, a)
            } else if start - a < 1 {
                return nil
            }
        }
        guard end - start + 1e-9 >= min(seconds, min(3, total / 2)) else { return nil }
        return SongSpot(start: start, duration: end - start, total: total)
    }

    func trimPrevious(audio: inout AudioSettings, clips: inout [NarrationClip]) -> Bool {
        let stop = start + fade
        let bgm = audio.bgmRange(total: total)
        var changed = false
        if audio.bgmURL != nil, bgm.start <= start, bgm.end > stop {
            audio.setBGMRange(start: bgm.start, end: stop, total: total)
            changed = true
        }
        for i in clips.indices where clips[i].isMusic {
            let other = clips[i]
            guard other.start < start, other.end > stop else { continue }
            let length = stop - other.start
            clips[i].duration = length
            clips[i].fadeIn = min(other.fadeIn, length)
            clips[i].fadeOut = min(length, max(other.fadeOut, fade))
            changed = true
        }
        return changed
    }
}

struct EffectSpot: Equatable {
    let start: Double
    let duration: Double

    static func choices(at time: Double, seconds: Double, total: Double) -> [EffectSpot] {
        guard time.isFinite, seconds.isFinite, total.isFinite,
        seconds > 0.01, total > 0.01 else { return [] }
        let start = max(0, time)
        if start + seconds <= total {
            return [EffectSpot(start: start, duration: seconds)]
        }
        let fit = EffectSpot(start: max(0, total - seconds), duration: min(seconds, total))
        guard start > fit.start, total - start > 0.01 else { return [fit] }
        return [fit, EffectSpot(start: start, duration: total - start)]
    }
}
