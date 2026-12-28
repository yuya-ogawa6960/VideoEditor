import AVFoundation
import Foundation
import Vision

// =====================================================================
// BoardFinisher.swift — スケボー・スノボの作品の仕上げ(TrendFinisher から呼ぶ)
//
//   スケボー: 近くで撮った場面は魚眼 + 昔のビデオ、足元などの短い場面は昔のビデオと白黒コピー、全体にうすい粒子。
//   スノボ: 効果は足さない(雪の白と空の青を、色だけで見せる)。
//   効果は映像だけにかかり、文字と字幕にはかからない。足したものは AutoEditReport.Additions に覚えて、作り直すときに外す。
// =====================================================================

/// 技を並べて作ったときの、仕上げに渡すこと(AutoEditor.build の foundBoard)
struct BoardCut {
    var sport: BoardSport
    /// できあがりのクリップの ID ごとの役割
    var roles: [UUID: SkatePlan.Role] = [:]
    /// 途中で切らない所(元の作品のクリップの ID と、元素材の秒)
    var tries: [AutoEditShotHint] = []
    /// 撮ったときの音に、もう大きな音楽が入っているか
    var isLoud = false
}

enum BoardFinisher {
    /// 全体にかける粒子と、四すみの暗さ
    static let grain = 0.16
    static let vignette = 0.12

    /// 雪の上の、風の音を下げる設定
    static let wind = SoundCleanup(.scene, noise: 0.6)

    /// 効果と質感を足して、足したものを added に覚える
    static func finish(_ result: inout ProjectSnapshot, cut: BoardCut, close: Set<UUID>, added: inout AutoEditReport.Additions) {
        switch cut.sport {
        case .skate:
            let fresh = effects(for: shots(in: result, cut: cut, close: close))
            if !fresh.isEmpty {
                result.videoEffects = (result.videoEffects + fresh).sorted { $0.start < $1.start }
                added.effects = fresh.map(\.id)
            }
            if result.documentary.filmGrain == 0 {
                result.documentary.filmGrain = grain
                added.grain = grain
            }
            if result.documentary.vignette == 0 {
                result.documentary.vignette = vignette
                added.vignette = vignette
            }
        case .snow:
            // 曲があれば、風の音は、音量を下げるだけで足りる
            guard result.audio.bgmURL == nil else { return }
            for i in result.clips.indices where cut.roles[result.clips[i].id] != nil {
                guard result.clips[i].hasAudio, result.clips[i].audio.effects.shownCleanup == nil else { continue }
                result.clips[i].audio.effects.clean(wind)
                added.cleaned = true
            }
        }
    }

    /// できあがりの場面 1 つ
    struct Shot {
        var start: Double
        var end: Double
        var role: SkatePlan.Role
        /// 人が大きく写っているか
        var isClose = false
    }

    /// できあがりの順に並べた場面。覚えていないクリップ(あとから足した所)は入れない
    static func shots(in snapshot: ProjectSnapshot, cut: BoardCut, close: Set<UUID>) -> [Shot] {
        zip(snapshot.clips, CompositionBuilder.timelineLayout(for: snapshot)).compactMap { clip, place in
            cut.roles[clip.id].map { Shot(start: place.start, end: place.end, role: $0, isClose: close.contains(clip.id)) }
        }
    }

    /// 足す効果。短い場面だけの、強い効果は、30 秒に 1 回まで
    static func effects(for shots: [Shot]) -> [VideoEffectClip] {
        var result: [VideoEffectClip] = []
        func add(_ type: VideoEffectType, _ shot: Shot, _ intensity: Double) {
            result.append(VideoEffectClip(type: type, start: shot.start, duration: shot.end - shot.start, intensity: intensity))
        }
        let total = shots.map(\.end).max() ?? 0
        var copies = max(1, min(2, Int((total / 30).rounded())))
        var lastCopy = -Double.infinity
        for shot in shots where shot.end - shot.start >= 0.3 {
            switch shot.role {
            case .detail:
                if copies > 0, shot.end - shot.start <= 2.2, shot.start - lastCopy >= 15 {
                    add(.photocopy, shot, 0.7)
                    copies -= 1
                    lastCopy = shot.start
                } else {
                    add(.oldCamcorder, shot, 0.6)
                }
            case .closing:
                add(.oldCamcorder, shot, 0.6)
            case .opening, .attempt, .best:
                guard shot.isClose else { continue }
                add(.fisheye, shot, 0.35)
                add(.oldCamcorder, shot, 0.45)
            case .replay:
                break
            }
        }
        return result
    }

    /// 人が大きく写っている場面(着地のあたりのコマで、人の高さが画面の半分以上)。調べられなければ、入れない
    static func closeShots(in snapshot: ProjectSnapshot, cut: BoardCut) async -> Set<UUID> {
        guard cut.sport == .skate else { return [] }
        var result = Set<UUID>()
        for clip in snapshot.clips where !clip.isStill {
            guard let role = cut.roles[clip.id], role == .opening || role == .attempt || role == .best else { continue }
            if Task.isCancelled { return result }
            let length = clip.trimmedDuration
            var heights: [Double] = []
            for share in [0.35, 0.5, 0.65] {
                heights.append(await height(ofPersonIn: clip.url, at: clip.startTime + length * share))
            }
            if heights.sorted()[1] >= 0.5 { result.insert(clip.id) }
        }
        return result
    }

    /// いちばん大きく写っている人の高さ(画面の高さに対する割合。いなければ 0)
    private static func height(ofPersonIn url: URL, at time: Double) async -> Double {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 640)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.1, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.1, preferredTimescale: 600)
        guard let image = try? await generator.image(at: CMTime(seconds: max(0, time), preferredTimescale: 600)).image else { return 0 }
        let request = VNDetectHumanRectanglesRequest()
        request.upperBodyOnly = false
        try? VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).filter { $0.confidence >= 0.5 }.map { Double($0.boundingBox.height) }.max() ?? 0
    }
}
