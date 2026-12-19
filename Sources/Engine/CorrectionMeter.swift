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

    func counted(_ token: UUID) -> Set<String> {
        Set(last.compactMap { $0.value == token ? $0.key : nil })
    }

    static func differences(_ a: ProjectSnapshot, _ b: ProjectSnapshot,
                            skipping done: Set<String> = []) -> [String] {
        var keys = [String]()
        let restored = (b.autoEditReport?.recipe?.restoredKeeps?.count ?? 0) >
            (a.autoEditReport?.recipe?.restoredKeeps?.count ?? 0)
        if restored && !done.contains("restore") { keys.append("restore") }
        var cut = !restored && !done.contains("cut")
        var color = !done.contains("color")
        var volume = !done.contains("volume")
        if a.clips.count != b.clips.count {
            if cut { keys.append("cut") }
        } else if cut || color || volume {
            for (x,y) in zip(a.clips,b.clips) {
                if cut && (x.id != y.id || x.startTime != y.startTime || x.endTime != y.endTime) {
                    keys.append("cut"); cut = false
                }
                guard x.id == y.id else { continue }
                if color && x.filter != y.filter { keys.append("color"); color = false }
                if volume && x.audio.volume != y.audio.volume { keys.append("volume"); volume = false }
                if !cut && !color && !volume { break }
            }
        }
        var layout = !done.contains("layout")
        var text = !done.contains("text")
        if layout && a.subtitleStyle != b.subtitleStyle { keys.append("layout"); layout = false }
        if (text || layout) && a.subtitles.count == b.subtitles.count {
            for (x,y) in zip(a.subtitles,b.subtitles) where x.id == y.id {
                if text && x.text != y.text { keys.append("text"); text = false }
                if layout && x.individualStyle != y.individualStyle { keys.append("layout"); layout = false }
                if !text && !layout { break }
            }
        }
        let music = !done.contains("music")
        guard music || volume else { return keys }
        let am = a.narration.filter { $0.isMusic }
        let bm = b.narration.filter { $0.isMusic }
        if music && (a.audio.bgmURL != b.audio.bgmURL || am.map({ $0.url }) != bm.map({ $0.url })) {
            keys.append("music")
        } else if volume && (a.audio.bgmVolume != b.audio.bgmVolume ||
                    a.audio.originalVolume != b.audio.originalVolume ||
                    am.map({ $0.volume }) != bm.map({ $0.volume })) {
            keys.append("volume")
        }
        return keys
    }
}

enum CorrectionMeter {
    // Only pending is touched by the UI. Comparisons and storage are serialized off-main.
    private struct Batch {
        let id: UUID
        let token: UUID
        let before: ProjectSnapshot
        var after: ProjectSnapshot
    }
    private static let queue = DispatchQueue(label: "vm.corrections", qos: .utility)
    private static let lock = NSLock()
    private static var pending: Batch?
    private static var scheduled = false
    private static var records = read()

    static let storageKey = "vm.phase0.corrections.v1"
    private static func read() -> [String: CorrectionCounts] {
        guard let d = UserDefaults.standard.data(forKey: storageKey) else { return [:] }
        return (try? JSONDecoder().decode([String: CorrectionCounts].self, from: d)) ?? [:]
    }
    private static func write(_ id: UUID, _ entry: CorrectionCounts) {
        if records.count >= 40 && records[id.uuidString] == nil,
           let key = records.first(where: { $0.value.sent })?.key ?? records.keys.first {
            records.removeValue(forKey: key)
        }
        records[id.uuidString] = entry
        if let d = try? JSONEncoder().encode(records) {
            UserDefaults.standard.set(d, forKey: storageKey)
        }
    }
    private static func enqueueLocked() {
        guard let item = pending else { return }
        pending = nil
        queue.async {
            guard Analytics.shared.isEnabled, var entry = records[item.id.uuidString],
                  !entry.sent, entry.report == item.after.autoEditReport?.id else { return }
            let keys = CorrectionCounts.differences(item.before, item.after,
                                                   skipping: entry.counted(item.token))
            guard !keys.isEmpty else { return }
            for key in keys { entry.add(key, token: item.token) }
            write(item.id, entry)
        }
    }

    private static func drain() {
        lock.lock()
        enqueueLocked()
        lock.unlock()
    }

    static func reset() {
        lock.lock()
        pending = nil
        lock.unlock()
        queue.sync {
            records.removeAll()
            UserDefaults.standard.removeObject(forKey: storageKey)
        }
    }

    static func begin(_ id: UUID, _ snapshot: ProjectSnapshot, retry: Bool) {
        guard Analytics.shared.isEnabled, let report = snapshot.autoEditReport else { return }
        drain()
        queue.sync {
            var entry = CorrectionCounts(report: report.id)
            if retry {
                if let old = records[id.uuidString], !old.sent { entry.values = old.values }
                entry.add("retry", token: report.id)
            }
            write(id, entry)
        }
    }

    static func observe(_ id: UUID, _ a: ProjectSnapshot, _ b: ProjectSnapshot, token: UUID?) {
        guard let token, let report = b.autoEditReport, a.autoEditReport?.id == report.id else { return }
        lock.lock()
        defer { lock.unlock() }
        if pending?.id == id && pending?.token == token && pending?.after.autoEditReport?.id == report.id {
            pending?.after = b
        } else {
            enqueueLocked()
            pending = Batch(id: id, token: token, before: a, after: b)
        }
        guard !scheduled else { return }
        scheduled = true
        queue.asyncAfter(deadline: .now() + 0.25) {
            lock.lock()
            scheduled = false
            enqueueLocked()
            lock.unlock()
        }
    }

    static func finish(_ id: UUID, _ snapshot: ProjectSnapshot) {
        guard Analytics.shared.isEnabled, let report = snapshot.autoEditReport else { return }
        drain()
        let result: CorrectionCounts? = queue.sync {
            guard var entry = records[id.uuidString], !entry.sent, entry.report == report.id else { return nil }
            entry.sent = true
            write(id, entry)
            return entry
        }
        guard let entry = result else { return }
        var params = entry.values.mapValues { String($0) }
        params["length"] = Analytics.durationBucket(CompositionBuilder.playbackDuration(for: snapshot))
        params["style"] = report.recipe?.patternID == nil ? "0" : "1"
        Analytics.shared.track("edit_correction_summary", params)
    }
}
