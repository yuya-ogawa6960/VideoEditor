import Foundation

enum EditKeeps {
    typealias Shot = AutoEditShotHint

    static func overlaps(_ scene: AutoEditScene, _ shots: [Shot]) -> Bool {
        shots.contains {
            $0.clipID == scene.clipID &&
            min($0.end, scene.end) - max($0.start, scene.start) > 0.000001
        }
    }

    static func intersection(_ shots: [Shot], _ wanted: [Shot]) -> [Shot] {
        var result: [Shot] = []
        for a in shots {
            for b in wanted where a.clipID == b.clipID {
                let start = max(a.start, b.start)
                let end = min(a.end, b.end)
                if end > start {
                    result.append(Shot(clipID: a.clipID, start: start, end: end))
                }
            }
        }
        return AutoEditScenes.merged(result)
    }
}

enum EditMusic {
    static func hasMusic(_ s: ProjectSnapshot) -> Bool {
        s.audio.bgmURL != nil || s.narration.contains { $0.isMusic }
    }

    static func settings(_ value: AutoEditSettings, for s: ProjectSnapshot, request: String) -> AutoEditSettings {
        var result = value
        if AutoEditOrder.explicitlyRemovesMusic(request) {
            result.wantsMusic = false
            result.useBGMBeats = false
        } else if hasMusic(s) {
            result.wantsMusic = true
            if s.audio.bgmURL == nil { result.useBGMBeats = false }
        }
        return result
    }

    static func input(_ s: ProjectSnapshot, request: String) -> ProjectSnapshot {
        AutoEditOrder.explicitlyRemovesMusic(request) ? removed(from: s) : s
    }

    /// 曲(BGM と、足した曲)と、その拍のマーカーをすべて外したもの
    static func removed(from s: ProjectSnapshot) -> ProjectSnapshot {
        var copy = s
        copy.audio.bgmURL = nil
        copy.audio.bgmName = nil
        copy.audio.bgmSourceStart = 0
        copy.narration.removeAll { $0.isMusic }
        copy.markers.removeAll { $0.fromBGM }
        return copy
    }

    static func copyTracks(from s: ProjectSnapshot, into target: ProjectSnapshot) -> ProjectSnapshot {
        var copy = target
        copy.audio = s.audio
        let tracks = s.narration.filter { $0.isMusic }
        copy.narration.removeAll { $0.isMusic }
        let ids = Set(copy.narration.map(\.id))
        copy.narration += tracks.filter { !ids.contains($0.id) }
        copy.markers.removeAll { $0.fromBGM }
        copy.markers += s.markers.filter { $0.fromBGM }
        copy.markers.sort { $0.time < $1.time }
        return copy
    }
}

enum TextDesignTrial {
    static func differs(_ a: TextClip, _ b: TextClip) -> Bool {
        a.style != b.style || TextLook(from: a) != TextLook(from: b)
    }

    static func shouldApply(_ template: TextTemplate, to clip: TextClip) -> Bool {
        clip.template != template
    }

    static func restored(_ opening: TextClip, current: TextClip) -> TextClip {
        guard opening.id == current.id else { return current }
        var result = current
        result.template = opening.template
        result.style = opening.style
        result.animIn = opening.animIn
        result.animInDuration = opening.animInDuration
        result.animOut = opening.animOut
        result.animOutDuration = opening.animOutDuration
        result.sound = opening.sound
        if current.keyframes.isEmpty {
            result.edgeAnchor = opening.edgeAnchor
            result.center = opening.center
            result.rotation = opening.rotation
        }
        return result
    }
}
