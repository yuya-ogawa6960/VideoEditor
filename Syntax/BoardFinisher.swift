import AVFoundation
import Foundation
import Vision

// =====================================================================
// BoardFinisher.swift — スケボー・スノボの作品の仕上げ(TrendFinisher から呼ぶ)
//
//   スケボー: 近くで撮った場面は魚眼 + 昔のビデオ、足元などの短い場面は昔のビデオと白黒コピー、全体にうすい粒子。
//     短い場面が無ければ、冒頭(短い動画では、はじめの挑戦)に昔のビデオ、別の挑戦の滑り出しに白黒コピー。
//     いちばんの技は、色のまま見せる(挑戦がほかに無いときだけ、滑り出しを白黒コピーにする)。
//   スノボ: 効果は足さない(雪の白と空の青を、色だけで見せる)。
//   効果は映像だけにかかり、文字と字幕にはかからない。足したものは AutoEditReport.Additions に覚えて、作り直すときに外す。
// =====================================================================

/// 技を並べて作ったときの、仕上げに渡すこと(AutoEditor.build の foundBoard)
struct BoardCut {
    var sport: BoardSport
    /// できあがりのクリップの ID ごとの役割
    var roles: [UUID: SkatePlan.Role] = [:]
    /// できあがりのクリップの ID ごとの、板を弾く所(元素材の秒)
    var pops: [UUID: Double] = [:]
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
        /// 板を弾く所(できあがりの秒)
        var pop: Double? = nil
        /// 人が大きく写っているか
        var isClose = false
    }

    /// できあがりの順に並べた場面。覚えていないクリップ(あとから足した所)は入れない
    static func shots(in snapshot: ProjectSnapshot, cut: BoardCut, close: Set<UUID>) -> [Shot] {
        zip(snapshot.clips, CompositionBuilder.timelineLayout(for: snapshot)).compactMap { clip, place in
            guard let role = cut.roles[clip.id] else { return nil }
            let pop = cut.pops[clip.id].map { place.start + clip.outputOffset(atSourceTime: $0) }
            return Shot(start: place.start, end: place.end, role: role, pop: pop, isClose: close.contains(clip.id))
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
        // 短い場面も近くの場面も無い動画でも、昔のビデオと白黒コピーを 1 回ずつは見せる。
        // 冒頭の見せ場は、12 秒より短い動画には無いので、はじめの挑戦に
        var old: Shot?
        if !result.contains(where: { $0.type == .oldCamcorder }) {
            old = shots.first { $0.role == .opening } ?? shots.first { $0.role == .attempt }
            if let old { add(.oldCamcorder, old, 0.6) }
        }
        if !result.contains(where: { $0.type == .photocopy }) {
            // まん中あたりの挑戦の、滑り出しだけ。板を弾く所で色が戻る
            let runs = shots.filter { $0.role == .attempt && $0.start != old?.start }.compactMap(runUp)
            let long = runs.filter { $0.end - $0.start >= 0.45 }
            // どれも短いとき(テンポの速い動画)は、いちばん長い滑り出しに
            var run = long.min { abs($0.start - total / 2) < abs($1.start - total / 2) }
            if run == nil { run = runs.max { $0.end - $0.start < $1.end - $1.start } }
            if run == nil { run = shots.last { $0.role == .best }.flatMap(runUp) }
            if let run { add(.photocopy, run, 0.7) }
        }
        return result.sorted { $0.start < $1.start }
    }

    /// 滑り出し(板を弾く少し前まで)。短すぎる・近くで撮ってある・弾く所が分からないなら nil
    private static func runUp(_ shot: Shot) -> Shot? {
        guard !shot.isClose, let pop = shot.pop, pop - 0.1 - shot.start >= 0.3 else { return nil }
        return Shot(start: shot.start, end: pop - 0.1, role: shot.role)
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
