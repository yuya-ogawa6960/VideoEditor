import AVFoundation
import Foundation

// =====================================================================
// BoardFootage.swift — スケボー・スノボの動画を調べて、挑戦(技)と、滑っている場面を集める
//
// 絵は 1 秒に 12 コマ、音は 16 kHz で、素材ごとに 1 回だけ読む。端末の中だけで調べ、どこにも送らない。
// 見つける計算は SkateSound(音)と SkateEyes(絵)、並べ方は SkatePlan、できあがりの効果は BoardFinisher。
// =====================================================================

/// 板に乗って滑る動画の種類
enum BoardSport: String, Equatable {
    case skate, snow
}

enum BoardFootage {
    struct Found {
        /// クリップごとの挑戦と場面(時刻は元素材の秒)
        var sources: [SkatePlan.Source] = []
        /// 会場の大きな曲が入っているクリップ
        var loud: Set<Int> = []

        var hasTries: Bool { sources.contains { !$0.tries.isEmpty } }

        /// 技の少し前から、着地の少しあとまで。できあがりの長さを詰めるときも、ここは切らない
        func whole(in clips: [Clip]) -> [AutoEditShotHint] {
            sources.filter { clips.indices.contains($0.clip) }.flatMap { source in
                source.tries.map {
                    AutoEditShotHint(clipID: clips[source.clip].id, start: max(source.start, $0.pop - 0.4),
                                     end: min(source.end, $0.landing + 0.6))
                }
            }
        }
    }

    /// 作品の素材を全部調べる。投げるのは、途中で止めたときの CancellationError だけ
    static func find(in snapshot: ProjectSnapshot, sport: BoardSport, excluded: Set<UUID> = [],
                     progress: ((Double) -> Void)? = nil) async throws -> Found {
        let used = snapshot.clips.enumerated().filter { !excluded.contains($0.element.id) && $0.element.trimmedDuration > 0.05 }
        let movies = used.filter { !$0.element.isStill }
        let total = max(0.1, movies.reduce(0) { $0 + $1.element.trimmedDuration })
        var seen: [Int: Entry] = [:]
        /// 今回、最後まで読めなかったファイル
        var failed: Set<String> = []
        var done = 0.0
        var reached = 0.0
        /// 読み直すときも、進み具合は戻さない
        func tell(_ value: Double) {
            guard value > reached else { return }
            reached = value
            progress?(min(1, value))
        }
        for (index, clip) in movies {
            let share = clip.trimmedDuration / total
            let before = done
            // 雪の上では、風と板の擦れる音ばかりで、音から技は分からない
            seen[index] = try await entry(for: clip, listens: sport == .skate, failed: &failed) { tell(before + share * $0) }
            done += share
            tell(done)
        }
        let spoken = movies.reduce(0) { $0 + spokenTime(in: $1.element) }
        let reference = SkateEyes.reference(of: movies.map { seen[$0.offset]?.looks ?? [] }, isTalk: spoken > 0.6 * total)
        var found = Found()
        for (index, clip) in used {
            if clip.isStill {
                // 写真は、短い場面として使う
                let end = min(clip.endTime, clip.startTime + 3)
                found.sources.append(SkatePlan.Source(clip: index, start: clip.startTime, end: end, speed: clip.speed,
                                                      scenes: [SkatePlan.Scene(start: clip.startTime, end: end, score: 0.5)], canSlow: false))
            } else if let entry = seen[index] {
                found.sources.append(source(index, clip, entry, reference: reference))
            }
        }
        let heard = movies.compactMap { item in seen[item.offset]?.levels.map { (clip: item.offset, levels: $0) } }
        for (item, isLoud) in zip(heard, SkateSound.loudMusic(in: heard.map { $0.levels })) where isLoud { found.loud.insert(item.clip) }
        return found
    }

    /// クリップで使っている範囲のうち、人がはっきり話している長さ(声を調べていなければ 0)。
    /// voiceRuns は、話のあとの物音まで入るので、友だちの声が時々入るだけの練習まで「話の動画」になってしまう
    private static func spokenTime(in clip: Clip) -> Double {
        let runs = HighlightAnalyzer.talkingRuns(for: clip.id) ?? HighlightAnalyzer.voiceRuns(for: clip.id)
        return runs.reduce(0) { sum, run in
            sum + max(0, min(clip.endTime, run.upperBound) - max(clip.startTime, run.lowerBound))
        }
    }

    private static func source(_ index: Int, _ clip: Clip, _ entry: Entry, reference: SkateEyes.Reference) -> SkatePlan.Source {
        let origin = clip.startTime
        var sounds: [SkateSound.Try] = []
        if let levels = entry.levels {
            let voices = HighlightAnalyzer.voiceRuns(for: clip.id).compactMap { run -> ClosedRange<Double>? in
                let from = max(0, run.lowerBound - origin)
                let to = min(clip.endTime, run.upperBound) - origin
                return to > from ? from...to : nil
            }
            sounds = SkateSound.tries(in: levels, voices: voices)
        }
        let all = SkateFinder.find(looks: entry.looks, reference: reference, sounds: sounds)
        let tries = all.tries.map { item -> SkateSound.Try in
            var moved = item
            moved.pop += origin
            moved.landing += origin
            moved.lastPop = item.lastPop.map { $0 + origin }
            moved.seenFrom = item.seenFrom.map { $0 + origin }
            moved.seenTo = item.seenTo.map { $0 + origin }
            moved.movesFrom = item.movesFrom.map { $0 + origin }
            moved.movesTo = item.movesTo.map { $0 + origin }
            return moved
        }
        let scenes = all.scenes.map { SkatePlan.Scene(start: $0.start + origin, end: $0.end + origin, score: $0.score) }
        return SkatePlan.Source(clip: index, start: clip.startTime, end: clip.endTime, speed: clip.speed, tries: tries, scenes: scenes,
                                canSlow: !clip.isReversed && !clip.speedCurve.enabled && clip.multicam.angles.isEmpty,
                                frameRate: entry.frameRate)
    }

    // MARK: - 素材を読む

    /// 素材 1 つの、lower〜upper(元素材の秒)を調べた結果
    private struct Entry {
        let url: URL
        let lower: Double
        let upper: Double
        var looks: [SkateEyes.Look] = []
        var levels: SkateSound.Levels? = nil
        var frameRate = 30.0
        /// 絵・音を、調べ終わったか
        var isSeen = false
        var isHeard = false
        /// 最後まで読めなかったときの、ファイルの大きさと日付(替わったら、また読む)
        var broken: String? = nil

        func covers(_ clip: Clip) -> Bool {
            url == clip.url && lower <= clip.startTime + 0.02 && upper >= clip.endTime - 0.02
        }

        /// クリップで使っている範囲だけ
        func part(_ clip: Clip) -> Entry {
            func cut<T>(_ values: [T], _ step: Double) -> [T] {
                let first = max(0, Int(((clip.startTime - lower) / step).rounded()))
                return Array(values.dropFirst(first).prefix(max(1, Int(((clip.endTime - clip.startTime) / step).rounded(.up)))))
            }
            var result = Entry(url: url, lower: clip.startTime, upper: clip.endTime)
            result.looks = cut(looks, 1 / SkateEyes.fps)
            result.levels = levels.map {
                SkateSound.Levels(sharp: cut($0.sharp, SkateSound.step), full: cut($0.full, SkateSound.step), low: cut($0.low, SkateSound.step))
            }
            result.frameRate = frameRate
            return result
        }
    }

    private static let lock = NSLock()
    /// 調べ終わった素材。作り直すたびに、同じ動画を読み直さない
    private static var known: [Entry] = []

    /// 読み終わったか。失敗したら、もう 1 回だけ試す
    private static func twice(_ read: () async throws -> Void) async throws -> Bool {
        for _ in 0..<2 {
            do {
                try await read()
                return true
            } catch {
                try Task.checkCancellation()
                if error is CancellationError { throw error }
            }
        }
        return false
    }

    /// ファイルを最後まで読めなかった回数
    private static var failures: [String: Int] = [:]

    /// ファイルの場所・大きさ・日付
    private static func mark(of url: URL) -> String {
        let about = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (about?[.size] as? NSNumber)?.int64Value ?? 0
        let date = (about?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "\(url.path)|\(size)|\(date)"
    }

    /// 読み終わったことにするか。最後まで読めなかったファイルは、次に作るとき、また読む。そのときも読めなければ、読めた所までで決める
    /// (作り直すたびに、長く待たせない)。failed: 今回もう数えたもの(1 つのファイルから分けたクリップは、まとめて 1 回と数える)
    private static func isDone(_ isComplete: Bool, _ file: String, _ part: String, failed: inout Set<String>) -> Bool {
        let key = "\(file)|\(part)"
        lock.lock()
        defer { lock.unlock() }
        if isComplete {
            failures[key] = nil
            return true
        }
        if failed.insert(key).inserted { failures[key, default: 0] += 1 }
        return failures[key, default: 0] >= 2
    }

    #if DEBUG
    /// 調べ終わったことにして、覚えてあるか(テスト用)
    static func remembers(_ clip: Clip) -> Bool {
        let file = mark(of: clip.url)
        return lock.withLock { known.contains { $0.covers(clip) && ($0.broken == nil || $0.broken == file) } }
    }
    #endif

    private static func entry(for clip: Clip, listens: Bool, failed: inout Set<String>,
                              progress: @escaping (Double) -> Void) async throws -> Entry {
        let file = mark(of: clip.url)
        let stored = lock.withLock { known.first { $0.covers(clip) && ($0.broken == nil || $0.broken == file) } }
        var entry = stored ?? Entry(url: clip.url, lower: clip.startTime, upper: clip.endTime)
        let (lower, upper) = (entry.lower, entry.upper)
        if !entry.isSeen {
            var looks: [SkateEyes.Look] = []
            var longest = -1.0
            // アプリを閉じたときなど、途中で止まることがあるので、もう 1 回だけ読む(長く読めた方を使う)。絵を読めない素材は、音だけで決める
            let isComplete = try await twice {
                let meter = SkateEyes.Meter(seconds: upper - lower)
                defer {
                    if meter.reached > longest {
                        looks = meter.looks
                        longest = meter.reached
                    }
                }
                try await AnalysisFrameReader.readFrames(url: clip.url, start: lower, end: upper, fps: SkateEyes.fps,
                                                         maxDimension: 320) { buffer, time in
                    if let frame = ShotQuality.measure(buffer) {
                        meter.add(grid: frame.grid, width: frame.gridWidth, height: frame.gridHeight, sharp: frame.sharpness, at: time - lower)
                    }
                    progress(0.95 * min(1, max(0, (time - lower) / max(0.1, upper - lower))))
                    return true
                }
            }
            entry.looks = looks
            entry.frameRate = await FlowSlowRenderer.sourceFrameRate(of: clip.url)
            if !isComplete { entry.broken = file }
            entry.isSeen = isDone(isComplete, file, "picture", failed: &failed)
        }
        if listens, clip.hasAudio, !entry.isHeard {
            var levels = SkateSound.Levels()
            let isComplete = try await twice {
                var meter = SkateSound.Meter()
                defer { if meter.levels.sharp.count > levels.sharp.count { levels = meter.levels } }
                _ = try await AudioAnalysisPCMReader.stream(url: clip.url, sampleRate: SkateSound.sampleRate, start: lower, end: upper) {
                    meter.add($0)
                }
            }
            entry.levels = levels.sharp.isEmpty ? nil : levels
            if !isComplete { entry.broken = file }
            entry.isHeard = isDone(isComplete, file, "sound", failed: &failed)
        }
        try Task.checkCancellation()
        // 途中までしか読めなかったものは、覚えておかない(次に作るとき、また読む)
        guard entry.isSeen else { return entry.part(clip) }
        var ready = entry
        if !ready.isHeard { ready.levels = nil }
        remember(ready)
        return entry.part(clip)
    }

    private static func remember(_ ready: Entry) {
        lock.withLock {
            known.removeAll { $0.url == ready.url && $0.lower >= ready.lower - 0.001 && $0.upper <= ready.upper + 0.001 }
            known.append(ready)
            if known.count > 200 { known.removeFirst(known.count - 200) }
        }
    }
}
