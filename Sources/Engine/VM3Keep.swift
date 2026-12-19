import Foundation

enum VM3Keep {
    static func allowsAI(protected: Bool, available: Bool) -> Bool { available && !protected }
    static func missed(target: Double, actual: Double, automatic: Bool) -> Bool {
        !automatic && target > 0 && actual.isFinite && actual > target + 0.04
    }

    static let key = "vm.w3.protect"
    static var enabled: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    static func rebase(_ old: [AutoEditShotHint], from: ProjectSnapshot, to: ProjectSnapshot) -> [AutoEditShotHint] {
        var result = [AutoEditShotHint]()
        for clip in to.clips {
            let sources = from.clips.filter { ClipOrigin.key($0) == ClipOrigin.key(clip) }
            for hint in old where sources.contains(where: { $0.id == hint.clipID }) {
                let a = max(clip.startTime, hint.start)
                let b = min(clip.endTime, hint.end)
                if b > a { result.append(.init(clipID: clip.id, start: a, end: b)) }
            }
        }
        return AutoEditScenes.merged(result)
    }

    static func hints(_ s: ProjectSnapshot) -> [AutoEditShotHint] {
        var result = [AutoEditShotHint]()
        let spans = s.subtitles.map { ($0.start, $0.end) } + s.textClips.map { ($0.start, $0.end) }
        for (clip, slot) in zip(s.clips, CompositionBuilder.timelineLayout(for: s)) {
            func add(_ a: Double, _ b: Double) {
                let x = clip.shownSourceTime(atOutputOffset: max(0, a - slot.start))
                let y = clip.shownSourceTime(atOutputOffset: min(slot.end, b) - slot.start)
                result.append(.init(clipID: clip.id, start: min(x,y), end: max(x,y)))
            }
            add(slot.start, slot.start + 0.25)
            add(max(slot.start, slot.end - 0.25), slot.end)
            for (a,b) in spans where b > slot.start && a < slot.end { add(a,b) }
        }
        return AutoEditScenes.merged(result)
    }

    static func valid(_ old: ProjectSnapshot, _ new: ProjectSnapshot) -> Bool {
        let ids = ClipOrigin.assign(new.clips, to: old.clips).compactMap { $0 }
        guard ids.count == new.clips.count, ids == ids.sorted(),
              Set(ids).count == old.clips.count else { return false }
        for i in old.clips.indices {
            let pieces = ids.indices.filter { ids[$0] == i }
            guard let a = pieces.first, let b = pieces.last,
                  abs(new.clips[a].startTime - old.clips[i].startTime) < 0.001,
                  abs(new.clips[b].endTime - old.clips[i].endTime) < 0.001 else { return false }
        }
        for cue in old.subtitles {
            guard new.subtitles.contains(where: { $0.id == cue.id && $0.text == cue.text &&
                abs($0.duration - cue.duration) < 0.04 }) else { return false }
        }
        for item in old.textClips where !item.isMosaic {
            guard new.textClips.contains(where: { $0.id == item.id && abs($0.duration - item.duration) < 0.04 }) else { return false }
        }
        return true
    }
}
