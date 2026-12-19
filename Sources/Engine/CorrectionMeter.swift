import Foundation

// Approximation: count net categories touched within an undo transaction,
// only after a whole-project automatic edit. Never store project content.
struct CorrectionCounts: Codable {
    var report: UUID
    var values: [String: Int] = [:]
    var last: [String: UUID] = [:]
    var sent = false

    mutating func add(_ kind: String, token: UUID) {
        guard !sent, last[kind] != token else { return }
        last[kind] = token
        values[kind] = min(999, (values[kind] ?? 0) + 1)
    }

    static func differences(_ a: ProjectSnapshot, _ b: ProjectSnapshot) -> [String] {
        var keys = [String]()
        let restored = (b.autoEditReport?.recipe?.restoredKeeps?.count ?? 0) >
            (a.autoEditReport?.recipe?.restoredKeeps?.count ?? 0)
        if restored { keys.append("restore") }
        else if !a.clips.elementsEqual(b.clips, by: {
            $0.id == $1.id && $0.startTime == $1.startTime && $0.endTime == $1.endTime
        }) { keys.append("cut") }
        if a.subtitleStyle != b.subtitleStyle { keys.append("layout") }
        if a.subtitles.count == b.subtitles.count {
            for (old, new) in zip(a.subtitles, b.subtitles) where old.id == new.id {
                if old.text != new.text && !keys.contains("text") { keys.append("text") }
                if old.individualStyle != new.individualStyle && !keys.contains("layout") { keys.append("layout") }
            }
        }
        if a.clips.count == b.clips.count {
            for (old, new) in zip(a.clips, b.clips) where old.id == new.id {
                if old.filter != new.filter && !keys.contains("color") { keys.append("color") }
                if old.audio.volume != new.audio.volume && !keys.contains("volume") { keys.append("volume") }
            }
        }
        let am = a.narration.filter { $0.isMusic }
        let bm = b.narration.filter { $0.isMusic }
        if a.audio.bgmURL != b.audio.bgmURL || am.map({ $0.url }) != bm.map({ $0.url }) {
            keys.append("music")
        } else if a.audio.bgmVolume != b.audio.bgmVolume ||
                    a.audio.originalVolume != b.audio.originalVolume ||
                    am.map({ $0.volume }) != bm.map({ $0.volume }) {
            if !keys.contains("volume") { keys.append("volume") }
        }
        return keys
    }
}

enum CorrectionMeter {
    static let storageKey = "vm.phase0.corrections.v1"
    private static func read() -> [String: CorrectionCounts] {
        guard let d = UserDefaults.standard.data(forKey: storageKey) else { return [:] }
        return (try? JSONDecoder().decode([String: CorrectionCounts].self, from: d)) ?? [:]
    }
    private static func write(_ id: UUID, _ entry: CorrectionCounts) {
        var records = read()
        if records.count >= 40 && records[id.uuidString] == nil,
           let key = records.first(where: { $0.value.sent })?.key ?? records.keys.first {
            records.removeValue(forKey: key)
        }
        records[id.uuidString] = entry
        if let d = try? JSONEncoder().encode(records) {
            UserDefaults.standard.set(d, forKey: storageKey)
        }
    }
    static func begin(_ id: UUID, _ snapshot: ProjectSnapshot, retry: Bool) {
        guard Analytics.shared.isEnabled, let report = snapshot.autoEditReport else { return }
        var entry = CorrectionCounts(report: report.id)
        if retry {
            if let old = read()[id.uuidString], !old.sent { entry.values = old.values }
            entry.add("retry", token: report.id)
        }
        write(id, entry)
    }
    static func observe(_ id: UUID, _ a: ProjectSnapshot, _ b: ProjectSnapshot, token: UUID?) {
        guard let token, let report = b.autoEditReport, a.autoEditReport?.id == report.id,
              Analytics.shared.isEnabled, var entry = read()[id.uuidString],
              !entry.sent, entry.report == report.id else { return }
        let prior = entry.values
        for key in CorrectionCounts.differences(a,b) { entry.add(key, token: token) }
        if entry.values != prior { write(id, entry) }
    }
    static func finish(_ id: UUID, _ snapshot: ProjectSnapshot) {
        guard Analytics.shared.isEnabled, let report = snapshot.autoEditReport,
              var entry = read()[id.uuidString], !entry.sent, entry.report == report.id else { return }
        entry.sent = true
        write(id, entry)
        var params = entry.values.mapValues { String($0) }
        params["length"] = Analytics.durationBucket(CompositionBuilder.playbackDuration(for: snapshot))
        params["style"] = report.recipe?.patternID == nil ? "0" : "1"
        Analytics.shared.track("edit_correction_summary", params)
    }
}
