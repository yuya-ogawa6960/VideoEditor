import Foundation
import CryptoKit

struct VM4Baseline: Codable {
    struct Locks {
        var cues = Set<UUID>()
        var text = Set<UUID>()
        var starts = Set<UUID>()
        var ends = Set<UUID>()
    }
    private var cues = [UUID: Data]()
    private var text = [UUID: Data]()
    private var starts = [UUID: Double]()
    private var ends = [UUID: Double]()

    private struct Caption: Encodable {
        let line: String
        let translation: String?
        let duration: Int
        let x: Double?
        let y: Double?
        let style: StoredSubtitleStyle?
    }

    private static func digest<T: Encodable>(_ value: T) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(value) else { return nil }
        return Data(SHA256.hash(data: data))
    }

    // A ripple shifts every later cue. Compare its duration and content, not absolute time.
    private static func signature(_ c: SubtitleCue) -> Data? {
        guard c.duration.isFinite, c.duration < 1e9 else { return nil }
        return digest(Caption(line: c.text, translation: c.translatedText,
            duration: Int((c.duration * 1000).rounded()), x: c.placement?.x, y: c.placement?.y,
            style: c.individualStyle.map { StoredSubtitleStyle($0) }))
    }

    private static func signature(_ item: TextClip) -> Data? {
        var stored = StoredTextClip(item)
        stored.start = 0
        stored.duration = (stored.duration * 1000).rounded() / 1000
        return digest(stored)
    }

    /// 文字そのものの印(出る時刻と長さは入れない)。アプリが出した文字を、あとで手で直したかを見分けるのに使う
    static func mark(_ item: TextClip) -> Data? {
        var stored = StoredTextClip(item)
        stored.start = 0
        stored.duration = 0
        return digest(stored)
    }

    static func capture(_ s: ProjectSnapshot, carrying prior: ProjectSnapshot? = nil) -> Data? {
        let locked = prior.map(changes) ?? Locks()
        var base = Self()
        for c in s.subtitles where !locked.cues.contains(c.id) { base.cues[c.id] = signature(c) }
        for t in s.textClips where !locked.text.contains(t.id) { base.text[t.id] = signature(t) }
        let origins = prior.map { ClipOrigin.assign(s.clips, to: $0.clips) } ?? []
        for (i,c) in s.clips.enumerated() {
            var left = false, right = false
            if let prior, origins.indices.contains(i), let index = origins[i] {
                let old = prior.clips[index]
                left = locked.starts.contains(old.id) && abs(old.startTime - c.startTime) < 0.001
                right = locked.ends.contains(old.id) && abs(old.endTime - c.endTime) < 0.001
            }
            if !left { base.starts[c.id] = c.startTime }
            if !right { base.ends[c.id] = c.endTime }
        }
        return try? JSONEncoder().encode(base)
    }

    private static func read(_ report: AutoEditReport?) -> Self? {
        guard let data = report?.recipe?.manualBaseline else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    static func register(_ generated: [SubtitleCue], in project: EditorProject) {
        guard var base = read(project.autoEditReport) else { return }
        for cue in generated { base.cues[cue.id] = signature(cue) }
        project.autoEditReport?.recipe?.manualBaseline = try? JSONEncoder().encode(base)
    }

    static func changes(_ s: ProjectSnapshot) -> Locks {
        compare(s, data: s.autoEditReport?.recipe?.manualBaseline)
    }

    static func compare(_ s: ProjectSnapshot, data: Data?) -> Locks {
        let base = data.flatMap { try? JSONDecoder().decode(Self.self, from: $0) } ?? Self()
        var locks = Locks()
        for c in s.subtitles where base.cues[c.id] == nil || base.cues[c.id] != signature(c) {
            locks.cues.insert(c.id)
        }
        for t in s.textClips where !t.isMosaic && !t.isSticker {
            if base.text[t.id] == nil || base.text[t.id] != signature(t) { locks.text.insert(t.id) }
        }
        for clip in s.clips {
            if abs((base.starts[clip.id] ?? .infinity) - clip.startTime) > 0.0005 { locks.starts.insert(clip.id) }
            if abs((base.ends[clip.id] ?? .infinity) - clip.endTime) > 0.0005 { locks.ends.insert(clip.id) }
        }
        return locks
    }
}
