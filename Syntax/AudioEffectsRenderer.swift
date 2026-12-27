import Foundation
import AVFoundation
import Accelerate
import CryptoKit
import Observation

// =====================================================================
// 音声エフェクト(EQ・ピッチ・ボイスプリセット・ノイズ低減)の事前レンダリング。
//
// 処理した音声は Caches/ProcessedAudio/<hash>.m4a に保存し、CompositionBuilder が元素材の代わりに使う。
// 長い素材の一部だけを使うときは、作品で使う範囲(FXPlan)だけを処理する。その m4a の 0 秒は範囲の先頭になる。
//
// ノイズ低減(noiseReduction > 0)は、まず AI の音声分離(AudioVoiceIsolator。声だけを残す)を使い、
// 使えないときは次の 2 段構え:
//   1. スペクトルゲート(AudioEffectsSpectralDenoiser): STFT(窓 1024・ホップ 256・√Hann)で
//      ファイル全体の各周波数ビンの大きさの 10 パーセンタイルをノイズプロファイルとし、
//      各フレームで「大きさ − プロファイル × (1 + 2 × nr)」まで下げる(下限 0.1 ... 1 − 0.9nr)。
//      ゲインは周波数方向 3 ビン平均・時間方向に緩やかに戻してミュージカルノイズを抑える
//   2. 従来のハイパス + 軽いノイズゲート(EQ / ピッチのチェーンの中)
// =====================================================================

/// 音声効果で処理する範囲。合成 1 回ごとに作り、同じ素材・同じ効果の全区間を 1 つにまとめる
final class FXPlan {
    struct Key: Hashable {
        let url: URL
        let fx: AudioEffects
    }

    @TaskLocal static var span: Range<Double>? = nil
    private var bounds: [Key: Range<Double>] = [:]
    private var full = Set<Key>()
    /// 使うファイル。start: 元の素材の、どの秒から始まっているか
    typealias File = (url: URL, start: Double)
    /// 見つけたファイル(まだ無ければ url は nil)と、その範囲(nil なら素材の全部)
    typealias Found = (url: URL?, range: Range<Double>?)
    var found: [Key: Found] = [:]

    static func source(_ c: Clip) -> URL {
        c.isReversed ? (c.reversedURL ?? c.url) : c.url
    }

    /// 作品で使っている音と効果
    static func uses(_ s: ProjectSnapshot) -> Set<Key> {
        var uses = Set<Key>()
        for c in s.clips where !c.audio.effects.isIdentity {
            uses.insert(Key(url: c.url, fx: c.audio.effects))
            uses.insert(Key(url: source(c), fx: c.audio.effects))
        }
        for n in s.narration where !n.effects.isIdentity { uses.insert(Key(url: n.url, fx: n.effects)) }
        return uses
    }

    /// 「比較」で鳴らす元の音の、ファイルの中の秒。offset: 素材の秒(逆再生のファイルは、終わりから並んでいる)
    static func original(_ c: Clip, at offset: Double) -> (from: Double, to: Double) {
        guard c.isReversed, c.reversedURL != nil else { return (offset, c.endTime) }
        let end = c.reversedCoverage.upperBound
        return (offset - c.startTime + end - c.endTime, end - c.startTime)
    }

    init(_ s: ProjectSnapshot) {
        func include(_ k: Key, _ a: Double, _ b: Double) {
            guard !k.fx.isIdentity else { return }
            guard a.isFinite, b.isFinite, b > a else { full.insert(k); return }
            let r = bounds[k] ?? (a..<b)
            bounds[k] = min(r.lowerBound, a)..<max(r.upperBound, b)
        }
        for (i, c) in s.clips.enumerated() {
            let fx = c.audio.effects
            if fx.isIdentity { continue }
            let k = Key(url: c.url, fx: fx)
            if c.speedCurve.enabled || c.isReversed {
                full.insert(k)
                full.insert(Key(url: Self.source(c), fx: fx))
                continue
            }
            let before = i > 0 ? CompositionBuilder.contentHandle(from: s.clips[i-1], to: c) : 0
            let after = i+1 < s.clips.count ? CompositionBuilder.contentHandle(from: c, to: s.clips[i+1]) : 0
            let speed = max(c.speed, 0.01)
            include(k, c.startTime - max(before * speed, c.audio.audioLeadIn),
                c.endTime + max(after * speed, c.audio.audioTailOut))
        }
        for n in s.narration { include(Key(url: n.url, fx: n.effects), n.sourceStart, n.sourceEnd) }
    }

    func range(_ k: Key, duration: Double) -> Range<Double>? {
        guard !full.contains(k), let r = bounds[k],
        duration.isFinite, duration > 0 else { return nil }
        let a = max(0, floor((r.lowerBound - 4) / 30) * 30)
        let b = min(duration, ceil((r.upperBound + 4) / 30) * 30)
        guard b > a, b - a <= duration / 2 else { return nil }
        return a..<b
    }

    func resolve(_ k: Key) async -> Range<Double>? {
        guard !full.contains(k), bounds[k] != nil else { return nil }
        let asset = AVURLAsset(url: k.url)
        guard let duration = try? await asset.load(.duration),
        let r = range(k, duration: duration.seconds),
        let tracks = try? await asset.loadTracks(withMediaType: .audio),
        tracks.count == 1, let t = tracks.first,
        let time = try? await t.load(.timeRange),
        time.start == .zero, time.end.seconds > r.lowerBound else { return nil }
        return r
    }
}

enum AudioEffectsRendererError: LocalizedError {
    case noAudioTrack
    case cannotCreateBuffer
    case noSpace
    case renderFailed(String)

    var errorDescription: String? {
        switch self {
        case .noAudioTrack: return String(localized: "音声トラックがありません")
        case .cannotCreateBuffer: return String(localized: "音声バッファを確保できませんでした")
        case .noSpace: return String(localized: "iPhone の空き容量が足りません")
        case .renderFailed(let detail): return String(localized: "音声効果の処理に失敗しました: \(detail)")
        }
    }
}

extension Notification.Name {
    /// 合成に使う材料(音声効果の処理済みファイル・声の区間・BGM の拍)を裏で作り終えた。
    /// PlayerController が受けて、同じ内容でもプレビューを作り直す
    static let compositionMaterialsDidChange = Notification.Name("VideoMania.compositionMaterialsDidChange")
    /// プレビューのための音声効果を作れなかった(userInfo["url"] に元の音のファイル、["noSpace"] に空き容量が足りなかったか)。
    /// 編集画面が受けて知らせる
    static let audioEffectsDidFail = Notification.Name("VideoMania.audioEffectsDidFail")
}

/// いま計算している音(パネルの「処理中…」)
@MainActor
@Observable
final class SoundProgress {
    static let shared = SoundProgress()
    private var running: [FXPlan.Key: Int] = [:]

    func isRunning(_ url: URL, _ effects: AudioEffects) -> Bool { running[FXPlan.Key(url: url, fx: effects)] != nil }

    fileprivate func add(_ step: Int, _ use: FXPlan.Key) {
        let count = (running[use] ?? 0) + step
        running[use] = count > 0 ? count : nil
    }
}

enum AudioEffectsRenderer {
    private static let lock = NSLock()
    /// 計算しているもの(ファイルのキーごと)
    private static var inFlight: [String: (use: FXPlan.Key, task: Task<URL, Error>)] = [:]
    /// 書き出しなど、できあがるまで先へ進めない人(キーごと)。いる間は止めない
    private static var waiters: [String: Set<UUID>] = [:]
    /// プレビューのために裏で作り始めたキー(失敗しても起動中は試し直さない。作り直しのくり返しを防ぐ)
    private static var claims: [String: (use: FXPlan.Key, id: UUID)] = [:]
    /// パネルでいま決めている音(先に計算する)
    private static var front: FXPlan.Key?
    /// 作れなかったもの
    private static var failed: Set<FXPlan.Key> = []
    /// 「音をきれいに」で、消す雑音が見つからなかったもの
    private static var noiseless: Set<FXPlan.Key> = []
    /// プレビューで、部品(クリップ・追加した音)がいま鳴らしているファイル
    private static var playing: [UUID: (source: URL, file: URL, range: Range<Double>?)] = [:]

    /// 消す雑音が無かったか(この起動の間に処理したものだけ分かる)
    static func hadNoNoise(_ url: URL, effects: AudioEffects) -> Bool {
        lock.withLock { noiseless.contains(FXPlan.Key(url: url, fx: effects)) }
    }

    /// Caches/ProcessedAudio(必要に応じて作成)
    static var cacheDirectory: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = caches.appendingPathComponent("ProcessedAudio", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    // MARK: - キャッシュ

    /// 元ファイル(名前・サイズ・更新日時)と効果の値から決まるキー(起動をまたいでも同じ)
    static func cacheKey(for url: URL, effects: AudioEffects) -> String {
        var components: [String] = [url.lastPathComponent]
        if let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) {
            let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
            let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            components.append(String(size))
            components.append(String(format: "%.0f", modified))
        }
        components.append(String(format: "%.3f", effects.eqLow))
        components.append(String(format: "%.3f", effects.eqMid))
        components.append(String(format: "%.3f", effects.eqHigh))
        components.append(String(format: "%.3f", effects.pitchSemitones))
        components.append(effects.voicePreset.rawValue)
        components.append(String(format: "%.3f", effects.noiseReduction))
        components.append("v3")
        // 「音をきれいに」。使っていなければ、前の版と同じキー(作り直さない)
        if let c = effects.cleanup, !c.isIdentity {
            components.append(String(format: "clean1 %@ %.3f %.3f %.3f", c.kind.rawValue, c.noise, c.finish, c.space))
        }
        if let r = FXPlan.span {
            components += ["range", String(r.lowerBound), String(r.upperBound)]
        }
        let digest = SHA256.hash(data: Data(components.joined(separator: "|").utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    private static func cacheURL(for url: URL, effects: AudioEffects) -> URL {
        cacheDirectory.appendingPathComponent(cacheKey(for: url, effects: effects) + ".m4a")
    }

    /// 処理済みファイルがあればその URL(同期。effects が identity なら nil)
    static func cachedProcessedURL(for url: URL, effects: AudioEffects) -> URL? {
        guard !effects.isIdentity else { return nil }
        let target = cacheURL(for: url, effects: effects)
        guard FileManager.default.fileExists(atPath: target.path) else { return nil }
        markUsed(target)
        return target
    }

    /// 処理済みファイルの合計の上限と、上限を超えたときに残す日数
    private static let cacheLimitBytes: Int64 = 500 * 1024 * 1024
    private static let cacheKeepDays: Double = 3

    /// 使った日を覚える(古いものから片づけるため。1 日に 1 回だけ書く)
    private static func markUsed(_ url: URL) {
        let modified = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        guard let modified, Date().timeIntervalSince(modified) > 24 * 3600 else { return }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
    }

    /// 合計が上限を超えていたら、しばらく使っていないものから消す(消えても、必要になれば作り直す)
    private static func trimCache() {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        guard let items = try? fm.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: Array(keys)) else { return }
        var files: [(url: URL, date: Date, size: Int64)] = items.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
            return (url: url, date: values.contentModificationDate ?? .distantPast, size: Int64(values.fileSize ?? 0))
        }
        var total = files.reduce(Int64(0)) { $0 + $1.size }
        files.sort { $0.date < $1.date }
        let cutoff = Date().addingTimeInterval(-cacheKeepDays * 24 * 3600)
        for file in files where total > cacheLimitBytes && file.date < cutoff {
            if (try? fm.removeItem(at: file.url)) != nil { total -= file.size }
        }
    }

    /// 処理済みファイルを返す(無ければ、できあがるまで待つ)。effects が identity なら元の URL をそのまま返す
    static func processedURL(for url: URL, effects: AudioEffects) async throws -> URL {
        if effects.isIdentity { return url }
        return try await make(cacheKey(for: url, effects: effects), FXPlan.Key(url: url, fx: effects), claim: nil)
    }

    /// claim: プレビューのための計算の番号(claims)。nil なら、できあがるまで先へ進めない人のため
    /// (作品から消えても止めない。待つのをやめて、ほかに使う人もいなければ止める)
    private static func make(_ key: String, _ use: FXPlan.Key, claim: UUID?) async throws -> URL {
        let target = cacheDirectory.appendingPathComponent(key + ".m4a")
        if FileManager.default.fileExists(atPath: target.path) { return target }
        try Task.checkCancellation()
        let me = UUID()
        guard let task = start(key, use, target, claim: claim, waiter: claim == nil ? me : nil) else { throw CancellationError() }
        defer {
            lock.withLock {
                leave(key, me)
                if inFlight[key]?.task == task { inFlight[key] = nil }
            }
        }
        let made = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            lock.withLock {
                leave(key, me)
                if claim == nil, waiters[key] == nil, claims[key] == nil { task.cancel() }
            }
        }
        lock.withLock {
            // ほかの範囲で作れなかったことがあれば、それも、また試せるようにする
            if failed.remove(use) != nil { claims = claims.filter { $0.value.use != use || inFlight[$0.key] != nil } }
        }
        return made
    }

    /// 待つのをやめる(lock の中で呼ぶ)
    private static func leave(_ key: String, _ waiter: UUID) {
        waiters[key]?.remove(waiter)
        if waiters[key]?.isEmpty == true { waiters[key] = nil }
    }

    /// 計算を始める(同じものを計算中なら、それを使う)。始める前に claim が外されていたら nil
    private static func start(_ key: String, _ use: FXPlan.Key, _ target: URL, claim: UUID?, waiter: UUID?) -> Task<URL, Error>? {
        lock.withLock { () -> Task<URL, Error>? in
            if let claim, claims[key]?.id != claim { return nil }
            if let waiter { waiters[key, default: []].insert(waiter) }
            if let now = inFlight[key], !now.task.isCancelled { return now.task }
            let queue = front == use ? SoundQueue.panel : SoundQueue.others
            let task = Task(priority: .userInitiated) { () async throws -> URL in
                if FileManager.default.fileExists(atPath: target.path) { return target }
                do {
                    try await withTaskExecutorPreference(queue) {
                        try await AudioEffectsRenderer.render(source: use.url, effects: use.fx, to: target)
                    }
                } catch {
                    // 止めたあとの失敗は、どこで起きても「止めた」にする(「かけられませんでした」と知らせない)
                    if Task.isCancelled { throw CancellationError() }
                    throw error
                }
                return target
            }
            inFlight[key] = (use, task)
            return task
        }
    }

    /// 作品で使わなくなった計算を止める(値を変えた・元に戻した・クリップを消した)。これから始めるものも、始めない。
    /// 前は最後まで続いていたので、長い動画では、次に頼んだ音がいつまでも始まらなかった
    static func stopUnused(by snapshot: ProjectSnapshot) {
        guard lock.withLock({ front != nil || !claims.isEmpty || !inFlight.isEmpty }) else { return }
        let uses = FXPlan.uses(snapshot)
        lock.withLock {
            if let now = front, !uses.contains(now) { front = nil }
            for (key, now) in inFlight where waiters[key] == nil && !uses.contains(now.use) {
                now.task.cancel()
                inFlight[key] = nil
                claims[key] = nil
            }
            // 作れなかったもの(failed)は残す(同じ音を、何度も試し直さない)
            claims = claims.filter { uses.contains($0.value.use) || inFlight[$0.key] != nil || failed.contains($0.value.use) }
        }
    }

    // MARK: - プレビュー

    /// パネルで決めた音を、ほかより先に計算し始める(プレビューの作り直しを待たない)
    static func prepareFirst(_ url: URL, effects: AudioEffects, in snapshot: ProjectSnapshot) {
        let use = FXPlan.Key(url: url, fx: effects)
        lock.withLock {
            front = use
            // 前に作れなかったものも、選び直したら、もう一度試す
            if failed.remove(use) != nil { claims = claims.filter { $0.value.use != use } }
        }
        guard !effects.isIdentity else { return }
        Task(priority: .userInitiated) {
            let range = await FXPlan(snapshot).resolve(use)
            // 調べている間に、ほかの値にした・元に戻した
            guard lock.withLock({ front == use }) else { return }
            FXPlan.$span.withValue(range) {
                if cachedProcessedURL(for: url, effects: effects) == nil { prepareInBackground(url, effects: effects) }
            }
        }
    }

    /// プレビュー用: 処理済みファイルが無い音声効果を裏で作り、できたら .compositionMaterialsDidChange を送る
    /// (キャッシュが消えた・バックアップから戻した・動画を置き換えた・逆再生・読み上げの声の雰囲気などで、
    /// 前は表示だけ残って音に入らなかった)。書き出しは CompositionBuilder が processedURL を待つ
    static func prepareInBackground(_ url: URL, effects: AudioEffects) {
        guard !effects.isIdentity else { return }
        let use = FXPlan.Key(url: url, fx: effects)
        let key = cacheKey(for: url, effects: effects), id = UUID()
        let isNew = lock.withLock { () -> Bool in
            guard claims[key] == nil else { return false }
            claims[key] = (use, id)
            return true
        }
        guard isNew else { return }
        Task(priority: .utility) {
            await SoundProgress.shared.add(1, use)
            var trouble: Error?
            do { _ = try await make(key, use, claim: id) } catch { trouble = error }
            lock.withLock {
                if let trouble, !(trouble is CancellationError) {
                    failed.insert(use)
                } else if claims[key]?.id == id {
                    // できた・止めた: ファイルが無くなったり、また要るようになったりしたら、作り直せるように
                    claims[key] = nil
                }
            }
            await SoundProgress.shared.add(-1, use)
            if trouble is CancellationError { return }
            NotificationCenter.default.post(name: .compositionMaterialsDidChange, object: nil)
            // 作れなかった: 起動中は試し直さない(元の音のまま)。黙っていると、かかったと思ったままになるので知らせる
            guard let trouble else { return }
            var isFull = false
            if case AudioEffectsRendererError.noSpace = trouble { isFull = true }
            NotificationCenter.default.post(name: .audioEffectsDidFail, object: nil, userInfo: ["url": url, "noSpace": isFull])
        }
    }

    /// プレビューで部品 item が鳴らすファイル。新しい音を計算している間は、いま鳴らしているものを続ける
    /// (一度元の音に戻ると、効果が消えたように聞こえる)。無ければ nil(元の音)
    static func heard(_ found: FXPlan.Found, _ use: FXPlan.Key, by item: UUID) -> FXPlan.File? {
        lock.withLock {
            if let url = found.url {
                playing[item] = (use.url, url, found.range)
                return (url, found.range?.lowerBound ?? 0)
            }
            if !failed.contains(use), let now = playing[item], now.source == use.url, covers(now.range, found.range),
               FileManager.default.fileExists(atPath: now.file.path) {
                return (now.file, now.range?.lowerBound ?? 0)
            }
            playing[item] = nil
            return nil
        }
    }

    /// 部品 item は、もう効果を使っていない
    static func heardOriginal(by item: UUID) { _ = lock.withLock { playing.removeValue(forKey: item) } }

    private static func covers(_ range: Range<Double>?, _ other: Range<Double>?) -> Bool {
        guard let range else { return true }
        guard let other else { return false }
        return range.lowerBound <= other.lowerBound && range.upperBound >= other.upperBound
    }

    /// キャッシュをすべて削除する
    static func clearCache() {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil) else { return }
        for item in items {
            try? fm.removeItem(at: item)
        }
    }

    // MARK: - レンダリング

    /// 前の起動で途中になった計算の残り(長い動画では数百 MB になる)を片づける。この起動の最初の計算の前に 1 回だけ
    private static let removeLeftovers: Void = {
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: fm.temporaryDirectory.path)) ?? [] where name.hasPrefix("fx_") {
            try? fm.removeItem(at: fm.temporaryDirectory.appendingPathComponent(name))
        }
    }()

    /// 声を分けた音は、圧縮しないで一度書く(長い動画では数百 MB になる)。入りきらないなら、始める前にやめる
    private static func checkSpace(for input: URL, files: Int) throws {
        guard files > 0, let file = try? AVAudioFile(forReading: input) else { return }
        let bytes = Int64(file.length) * Int64(file.processingFormat.channelCount) * 4 * Int64(files)
        let free = StorageEstimator.availableBytes()
        if free > 0, free < bytes + 100 * 1024 * 1024 { throw AudioEffectsRendererError.noSpace }
    }

    private static func render(source: URL, effects: AudioEffects, to target: URL) async throws {
        _ = removeLeftovers
        let fm = FileManager.default
        let tempDirectory = fm.temporaryDirectory
        let extracted = tempDirectory.appendingPathComponent("fx_\(UUID().uuidString).m4a")
        let denoised = tempDirectory.appendingPathComponent("fx_\(UUID().uuidString)_nr.caf")
        let rendered = tempDirectory.appendingPathComponent("fx_\(UUID().uuidString)_out.m4a")
        defer {
            try? fm.removeItem(at: extracted)
            try? fm.removeItem(at: denoised)
            try? fm.removeItem(at: rendered)
        }
        // 動画コンテナでも確実に読めるよう、まず音声だけを m4a に取り出す
        let r = FXPlan.span
        try await MediaTools.exportAudio(from: source, start: r?.lowerBound, end: r?.upperBound, to: extracted)
        try Task.checkCancellation()

        // ノイズ低減: まず AI の音声分離(声だけを残す)。使えなければスペクトルゲート。
        // どちらも失敗したときは従来のゲート処理だけで続ける
        var chainInput = extracted
        if let cleanup = effects.cleanup, !cleanup.isIdentity {
            // ほかの効果が無ければ、直した音をそのまま使う(通す所を増やさない)
            var others = effects
            others.cleanup = nil
            let last = others.isIdentity && cleanup.space <= 0
            try checkSpace(for: extracted, files: (cleanup.kind == .voice && cleanup.noise > 0 ? 1 : 0) + (last ? 0 : 1))
            chainInput = try cleaned(extracted, cleanup, final: last ? rendered : nil, work: tempDirectory) { found in
                let use = FXPlan.Key(url: source, fx: effects)
                let isClean = cleanup.kind != .voice && cleanup.noise > 0 && !found.hasNoise
                lock.withLock {
                    noiseless.remove(use)
                    if isClean { noiseless.insert(use) }
                }
            }
            if last { return try place(rendered, at: target) }
        } else if effects.noiseReduction > 0 {
            do {
                try AudioVoiceIsolator.process(input: extracted, output: denoised, amount: effects.noiseReduction)
                chainInput = denoised
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try? fm.removeItem(at: denoised)
                do {
                    try AudioEffectsSpectralDenoiser.process(input: extracted, output: denoised, amount: effects.noiseReduction)
                    chainInput = denoised
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    chainInput = extracted
                }
            }
        }
        defer { if chainInput != extracted, chainInput != denoised { try? fm.removeItem(at: chainInput) } }
        try renderBlocking(input: chainInput, output: rendered, effects: effects)
        try place(rendered, at: target)
    }

    /// できた音を、決まった名前で置く。止めた計算とやり直した計算が重なって、先にできていたら、それを使う
    private static func place(_ rendered: URL, at target: URL) throws {
        try Task.checkCancellation()
        let fm = FileManager.default
        if !fm.fileExists(atPath: target.path) {
            do { try fm.moveItem(at: rendered, to: target) } catch where fm.fileExists(atPath: target.path) {}
        }
        trimCache()
    }

    /// 「音をきれいに」。final があれば、そこに仕上げて書く。戻り値: 直した音のファイル
    private static func cleaned(_ input: URL, _ cleanup: SoundCleanup, final: URL?, work: URL,
                                onFound: (SoundCleanCore.Findings) -> Void) throws -> URL {
        let fm = FileManager.default
        var source = input
        let voiced = work.appendingPathComponent("fx_\(UUID().uuidString)_voice.caf")
        defer { try? fm.removeItem(at: voiced) }
        if cleanup.kind == .voice, cleanup.noise > 0 {
            do {
                try AudioVoiceIsolator.process(input: input, output: voiced, amount: cleanup.voiceShare, best: true)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // AI の音声分離を使えない端末
                try? fm.removeItem(at: voiced)
                try AudioEffectsSpectralDenoiser.process(input: input, output: voiced, amount: cleanup.noise)
            }
            source = voiced
        }
        let output = final ?? work.appendingPathComponent("fx_\(UUID().uuidString)_clean.caf")
        do {
            onFound(try SoundCleaner.process(input: source, output: output, plan: cleanup.plan))
        } catch {
            try? fm.removeItem(at: output)
            throw error
        }
        return output
    }

    private static func renderBlocking(input inputURL: URL, output outputURL: URL, effects: AudioEffects) throws {
        let file = try AVAudioFile(forReading: inputURL)
        let format = file.processingFormat
        guard file.length > 0, format.channelCount > 0 else { throw AudioEffectsRendererError.noAudioTrack }

        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let eq = AVAudioUnitEQ(numberOfBands: 5)
        let timePitch = AVAudioUnitTimePitch()
        let distortion = AVAudioUnitDistortion()
        let reverb = AVAudioUnitReverb()
        engine.attach(player)
        engine.attach(eq)
        engine.attach(timePitch)
        engine.attach(distortion)
        engine.attach(reverb)
        configure(eq: eq, timePitch: timePitch, distortion: distortion, reverb: reverb, effects: effects)

        engine.connect(player, to: eq, format: format)
        engine.connect(eq, to: timePitch, format: format)
        engine.connect(timePitch, to: distortion, format: format)
        engine.connect(distortion, to: reverb, format: format)
        engine.connect(reverb, to: engine.mainMixerNode, format: format)

        let maxFrames: AVAudioFrameCount = 4096
        do {
            try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: maxFrames)
            try engine.start()
        } catch {
            throw AudioEffectsRendererError.renderFailed(error.localizedDescription)
        }
        player.scheduleFile(file, at: nil, completionHandler: nil)
        player.play()

        let outputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: Int(format.channelCount),
            AVEncoderBitRateKey: effects.cleanup == nil ? 192_000 : SoundCleaner.bitRate(for: format)
        ]
        if FileManager.default.fileExists(atPath: outputURL.path) {
            try? FileManager.default.removeItem(at: outputURL)
        }
        let outputFile = try AVAudioFile(forWriting: outputURL,
                                         settings: outputSettings,
                                         commonFormat: format.commonFormat,
                                         interleaved: format.isInterleaved)
        // ここを抜けるときに必ず閉じる(閉じるまで、終わりの部分はファイルに入っていない。放すだけでは、閉じるのが遅れることがある)
        defer { outputFile.close() }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat,
                                            frameCapacity: engine.manualRenderingMaximumFrameCount) else {
            throw AudioEffectsRendererError.cannotCreateBuffer
        }

        // 各ユニットの遅延分だけ先頭を捨て、末尾は余分に描画して元素材と同じタイムラインにそろえる
        let latencySeconds = eq.auAudioUnit.latency + timePitch.auAudioUnit.latency
            + distortion.auAudioUnit.latency + reverb.auAudioUnit.latency
        var framesToSkip = max(0, Int((latencySeconds * format.sampleRate).rounded()))
        let tailSeconds: Double = effects.voicePreset == .cathedral || (effects.cleanup?.space ?? 0) > 0 ? 2.5 : 0.3
        let totalFrames = file.length + AVAudioFramePosition(latencySeconds * format.sampleRate)
            + AVAudioFramePosition(tailSeconds * format.sampleRate)

        // スペクトル処理の後なのでゲートは控えめにかける
        let gate: AudioEffectsNoiseGate? = effects.noiseReduction > 0
            ? AudioEffectsNoiseGate(amount: effects.noiseReduction * 0.5, sampleRate: format.sampleRate)
            : nil

        var stalls = 0
        while engine.manualRenderingSampleTime < totalFrames {
            // 新しい値の処理に替わったら止める(長い素材で、要らなくなった処理が最後まで走っていた)
            if Task.isCancelled {
                player.stop()
                engine.stop()
                throw CancellationError()
            }
            let remaining = totalFrames - engine.manualRenderingSampleTime
            let count = AVAudioFrameCount(min(AVAudioFramePosition(buffer.frameCapacity), remaining))
            let status: AVAudioEngineManualRenderingStatus
            do {
                status = try engine.renderOffline(count, to: buffer)
            } catch {
                player.stop()
                engine.stop()
                throw AudioEffectsRendererError.renderFailed(error.localizedDescription)
            }
            switch status {
            case .success:
                stalls = 0
                gate?.process(buffer)
                try write(buffer, to: outputFile, skipping: &framesToSkip)
            case .insufficientDataFromInputNode, .cannotDoInCurrentContext:
                stalls += 1
                if stalls > 50 {
                    player.stop()
                    engine.stop()
                    throw AudioEffectsRendererError.renderFailed(String(localized: "音声を描画できませんでした"))
                }
            case .error:
                player.stop()
                engine.stop()
                throw AudioEffectsRendererError.renderFailed(String(localized: "描画エラー"))
            @unknown default:
                player.stop()
                engine.stop()
                throw AudioEffectsRendererError.renderFailed(String(localized: "不明な状態"))
            }
        }
        player.stop()
        engine.stop()
    }

    /// 先頭の skip フレームを捨てて書き込む
    private static func write(_ buffer: AVAudioPCMBuffer, to file: AVAudioFile, skipping skip: inout Int) throws {
        let n = Int(buffer.frameLength)
        guard n > 0 else { return }
        if skip <= 0 {
            try file.write(from: buffer)
            return
        }
        if skip >= n {
            skip -= n
            return
        }
        let count = n - skip
        guard !buffer.format.isInterleaved,
              let source = buffer.floatChannelData,
              let trimmed = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: AVAudioFrameCount(count)),
              let destination = trimmed.floatChannelData else {
            // 想定外の形式のときはそのまま書く(わずかな遅れが残るだけ)
            skip = 0
            try file.write(from: buffer)
            return
        }
        let channels = Int(buffer.format.channelCount)
        for c in 0..<channels {
            destination[c].update(from: source[c].advanced(by: skip), count: count)
        }
        trimmed.frameLength = AVAudioFrameCount(count)
        skip = 0
        try file.write(from: trimmed)
    }

    // MARK: - ユニット設定

    private static func configure(eq: AVAudioUnitEQ,
                                  timePitch: AVAudioUnitTimePitch,
                                  distortion: AVAudioUnitDistortion,
                                  reverb: AVAudioUnitReverb,
                                  effects: AudioEffects) {
        // bands: 0 ハイパス / 1 低域シェルフ / 2 中域 / 3 高域シェルフ / 4 ローパス
        let bands = eq.bands
        guard bands.count >= 5 else { return }
        bands[0].filterType = .highPass
        bands[0].frequency = 80
        bands[0].bandwidth = 0.5
        bands[0].bypass = true

        bands[1].filterType = .lowShelf
        bands[1].frequency = 150
        bands[1].gain = Float(min(max(effects.eqLow, -24), 24))
        bands[1].bypass = effects.eqLow == 0

        bands[2].filterType = .parametric
        bands[2].frequency = 1000
        bands[2].bandwidth = 1.5
        bands[2].gain = Float(min(max(effects.eqMid, -24), 24))
        bands[2].bypass = effects.eqMid == 0

        bands[3].filterType = .highShelf
        bands[3].frequency = 6000
        bands[3].gain = Float(min(max(effects.eqHigh, -24), 24))
        bands[3].bypass = effects.eqHigh == 0

        bands[4].filterType = .lowPass
        bands[4].frequency = 18_000
        bands[4].bandwidth = 0.5
        bands[4].bypass = true

        if effects.noiseReduction > 0 {
            bands[0].bypass = false
            bands[0].frequency = Float(80 + 80 * min(max(effects.noiseReduction, 0), 1))
        }

        var pitchCents = Float(effects.pitchSemitones * 100)
        distortion.bypass = true
        distortion.wetDryMix = 0
        reverb.bypass = true
        reverb.wetDryMix = 0

        switch effects.voicePreset {
        case .none:
            break
        case .robot:
            distortion.loadFactoryPreset(.speechCosmicInterference)
            distortion.wetDryMix = 45
            distortion.bypass = false
            pitchCents -= 200
        case .chipmunk:
            pitchCents += 700
        case .deep:
            pitchCents -= 500
        case .radio:
            bands[0].bypass = false
            bands[0].frequency = 300
            bands[4].bypass = false
            bands[4].frequency = 3400
            distortion.loadFactoryPreset(.speechRadioTower)
            distortion.wetDryMix = 25
            distortion.bypass = false
        case .telephone:
            bands[0].bypass = false
            bands[0].frequency = 400
            bands[4].bypass = false
            bands[4].frequency = 3000
            distortion.loadFactoryPreset(.multiDecimated2)
            distortion.wetDryMix = 15
            distortion.bypass = false
        case .cathedral:
            reverb.loadFactoryPreset(.cathedral)
            reverb.wetDryMix = 55
            reverb.bypass = false
        }

        // 「音をきれいに」のひびき。大聖堂を選んでいれば、そちらが響く
        if let space = effects.cleanup?.space, space > 0, effects.voicePreset != .cathedral {
            reverb.loadFactoryPreset(.mediumHall)
            reverb.wetDryMix = Float(6 + 24 * min(space, 1))
            reverb.bypass = false
        }

        timePitch.pitch = min(max(pitchCents, -2400), 2400)
        timePitch.rate = 1
        timePitch.overlap = 8
        timePitch.bypass = (pitchCents == 0)
        eq.globalGain = 0
    }
}

// MARK: - スペクトルゲート

/// 1 チャンネル分のストリーミング STFT/OLA の状態
private final class AudioEffectsDenoiseChannel {
    /// 入力(先頭に n − hop 個の 0 を詰めてある)。input[0] の絶対位置が base
    var input: [Float]
    /// input と同じ基準で重ね合わせた出力
    var output: [Float]
    var base = 0
    /// 次に処理するフレームの絶対位置
    var nextFrame = 0
    /// 出力済みの絶対位置
    var emitted = 0
    var previousGains: [Float]
    /// 書き出し待ちのサンプル
    var pending: [Float] = []

    init(n: Int, hop: Int, bins: Int) {
        input = [Float](repeating: 0, count: n - hop)
        output = [Float](repeating: 0, count: n - hop)
        previousGains = [Float](repeating: 1, count: bins)
    }
}

/// スペクトルゲートによるノイズ低減(STFT 1024 / ホップ 256 / √Hann 窓、vDSP の実数 FFT)。
/// パス 1 でノイズプロファイル(各ビンの 10 パーセンタイル)を集め、パス 2 でゲインをかけて書き出す。
/// 出力は入力と同じサンプル数・同じチャンネル数の float32 CAF。
private final class AudioEffectsSpectralDenoiser {
    private let n = 1024
    private let log2n: vDSP_Length = 10
    private let hop = 256
    /// 複素ビン数(realp[0] = 直流、imagp[0] = ナイキスト)
    private let halfN = 512
    private let setup: FFTSetup
    private let window: [Float]
    /// 1 / 窓の二乗をホップごとに重ねた和
    private let olaScale: Float
    private let realp: UnsafeMutablePointer<Float>
    private let imagp: UnsafeMutablePointer<Float>
    private let frame: UnsafeMutablePointer<Float>
    private let magnitudes: UnsafeMutablePointer<Float>
    private let gains: UnsafeMutablePointer<Float>
    private var smoothedGains: [Float]

    init?() {
        guard let created = vDSP_create_fftsetup(10, FFTRadix(kFFTRadix2)) else { return nil }
        setup = created
        let length = 1024
        let hopLength = 256
        var w = [Float](repeating: 0, count: length)
        for i in 0..<length {
            let hann = 0.5 - 0.5 * cos(2 * Double.pi * Double(i) / Double(length))
            w[i] = Float(sqrt(max(0, hann)))
        }
        window = w
        var sum: Float = 0
        for i in 0..<hopLength {
            var s: Float = 0
            var k = i
            while k < length {
                s += w[k] * w[k]
                k += hopLength
            }
            sum += s
        }
        let mean = sum / Float(hopLength)
        olaScale = mean > 0 ? 1 / mean : 0.5
        realp = UnsafeMutablePointer<Float>.allocate(capacity: 512)
        imagp = UnsafeMutablePointer<Float>.allocate(capacity: 512)
        frame = UnsafeMutablePointer<Float>.allocate(capacity: length)
        magnitudes = UnsafeMutablePointer<Float>.allocate(capacity: 512)
        gains = UnsafeMutablePointer<Float>.allocate(capacity: 512)
        realp.initialize(repeating: 0, count: 512)
        imagp.initialize(repeating: 0, count: 512)
        frame.initialize(repeating: 0, count: length)
        magnitudes.initialize(repeating: 0, count: 512)
        gains.initialize(repeating: 1, count: 512)
        smoothedGains = [Float](repeating: 1, count: 512)
    }

    deinit {
        vDSP_destroy_fftsetup(setup)
        realp.deallocate()
        imagp.deallocate()
        frame.deallocate()
        magnitudes.deallocate()
        gains.deallocate()
    }

    static func process(input: URL, output: URL, amount: Double) throws {
        guard let denoiser = AudioEffectsSpectralDenoiser() else {
            throw AudioEffectsRendererError.renderFailed(String(localized: "FFT を準備できませんでした"))
        }
        try denoiser.run(input: input, output: output, amount: amount)
    }

    // MARK: FFT

    /// input(n サンプル)に窓をかけて FFT。realp / imagp に結果、magnitudes に各ビンの大きさ。戻り値はナイキストの大きさ
    private func forward(_ input: UnsafePointer<Float>) -> Float {
        vDSP_vmul(input, 1, window, 1, frame, 1, vDSP_Length(n))
        var split = DSPSplitComplex(realp: realp, imagp: imagp)
        frame.withMemoryRebound(to: DSPComplex.self, capacity: halfN) { complexPointer in
            vDSP_ctoz(complexPointer, 2, &split, 1, vDSP_Length(halfN))
        }
        vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
        vDSP_zvabs(&split, 1, magnitudes, 1, vDSP_Length(halfN))
        let nyquist = abs(imagp[0])
        magnitudes[0] = abs(realp[0])
        return nyquist
    }

    /// realp / imagp を逆変換し、窓をかけて output に加算する
    private func inverseAdd(into output: UnsafeMutablePointer<Float>) {
        var split = DSPSplitComplex(realp: realp, imagp: imagp)
        vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_INVERSE))
        frame.withMemoryRebound(to: DSPComplex.self, capacity: halfN) { complexPointer in
            vDSP_ztoc(&split, 1, complexPointer, 2, vDSP_Length(halfN))
        }
        var scale = olaScale / Float(2 * n)
        vDSP_vsmul(frame, 1, &scale, frame, 1, vDSP_Length(n))
        vDSP_vmul(frame, 1, window, 1, frame, 1, vDSP_Length(n))
        vDSP_vadd(output, 1, frame, 1, output, 1, vDSP_Length(n))
    }

    /// magnitudes とプロファイルからビンごとのゲインを作り、スペクトルに掛ける
    private func applyGains(profile: [Float], nyquistMagnitude: Float, over: Float, floorGain: Float,
                            previous: inout [Float]) {
        for k in 0..<halfN {
            let magnitude = magnitudes[k]
            let threshold = profile[k] * over
            var g = floorGain
            if magnitude > 1e-9 {
                g = max(floorGain, (magnitude - threshold) / magnitude)
            }
            gains[k] = g
        }
        // 周波数方向に 3 ビン平均、時間方向には前のゲインの 0.6 倍を下回らないようにする
        for k in 0..<halfN {
            let lo = max(0, k - 1)
            let hi = min(halfN - 1, k + 1)
            var s: Float = 0
            for j in lo...hi { s += gains[j] }
            let average = s / Float(hi - lo + 1)
            smoothedGains[k] = max(average, previous[k] * 0.6)
        }
        for k in 0..<halfN {
            gains[k] = smoothedGains[k]
            previous[k] = smoothedGains[k]
        }
        // ナイキスト
        var nyquistGain = floorGain
        let nyquistThreshold = profile[halfN - 1] * over
        if nyquistMagnitude > 1e-9 {
            nyquistGain = max(floorGain, (nyquistMagnitude - nyquistThreshold) / nyquistMagnitude)
        }
        realp[0] *= gains[0]
        imagp[0] *= nyquistGain
        let rest = vDSP_Length(halfN - 1)
        vDSP_vmul(realp + 1, 1, gains + 1, 1, realp + 1, 1, rest)
        vDSP_vmul(imagp + 1, 1, gains + 1, 1, imagp + 1, 1, rest)
    }

    // MARK: 実行

    private func run(input: URL, output: URL, amount: Double) throws {
        let file = try AVAudioFile(forReading: input)
        let format = file.processingFormat
        let channels = Int(format.channelCount)
        let length = Int(file.length)
        guard length > 0, channels > 0, !format.isInterleaved, format.commonFormat == .pcmFormatFloat32 else {
            throw AudioEffectsRendererError.renderFailed(String(localized: "対応していない音声形式です"))
        }
        let nr = Float(min(max(amount, 0), 1))
        let blockFrames: AVAudioFrameCount = 32_768
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: blockFrames) else {
            throw AudioEffectsRendererError.cannotCreateBuffer
        }

        // パス 1: ノイズプロファイル(各ビンの大きさの 10 パーセンタイルをヒストグラムで求める)
        let bucketCount = 96
        let minDB: Float = -120
        let stepDB: Float = 1.25
        var histogram = [Int32](repeating: 0, count: channels * halfN * bucketCount)
        var carries = [[Float]](repeating: [], count: channels)
        var frameCount = 0
        while true {
            if Task.isCancelled { throw CancellationError() }
            try file.read(into: buffer, frameCount: blockFrames)
            let count = Int(buffer.frameLength)
            if count == 0 { break }
            guard let data = buffer.floatChannelData else { break }
            for c in 0..<channels {
                carries[c].append(contentsOf: UnsafeBufferPointer(start: data[c], count: count))
                var offset = 0
                let available = carries[c].count
                let channelBase = c * halfN * bucketCount
                while offset + n <= available {
                    let frameOffset = offset
                    carries[c].withUnsafeBufferPointer { pointer in
                        if let baseAddress = pointer.baseAddress {
                            _ = forward(baseAddress + frameOffset)
                        }
                    }
                    for k in 0..<halfN {
                        let db = 20 * log10f(magnitudes[k] + 1e-9)
                        var bucket = Int((db - minDB) / stepDB)
                        bucket = min(bucketCount - 1, max(0, bucket))
                        histogram[channelBase + k * bucketCount + bucket] += 1
                    }
                    offset += n   // パス 1 は重ねない
                    if c == 0 { frameCount += 1 }
                }
                if offset > 0 {
                    carries[c].removeFirst(offset)
                }
            }
        }
        guard frameCount > 0 else {
            throw AudioEffectsRendererError.renderFailed(String(localized: "音声が短すぎます"))
        }
        var profiles = [[Float]](repeating: [Float](repeating: 0, count: halfN), count: channels)
        for c in 0..<channels {
            for k in 0..<halfN {
                let baseIndex = c * halfN * bucketCount + k * bucketCount
                var total: Int32 = 0
                for b in 0..<bucketCount { total += histogram[baseIndex + b] }
                guard total > 0 else { continue }
                let target = Int32((Float(total) * 0.1).rounded(.up))
                var cumulative: Int32 = 0
                var chosen = bucketCount - 1
                for b in 0..<bucketCount {
                    cumulative += histogram[baseIndex + b]
                    if cumulative >= target && cumulative > 0 {
                        chosen = b
                        break
                    }
                }
                let db = minDB + stepDB * Float(chosen + 1)
                profiles[c][k] = powf(10, db / 20)
            }
        }

        // パス 2: ゲートをかけて書き出す
        file.framePosition = 0
        let fileSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        if FileManager.default.fileExists(atPath: output.path) {
            try? FileManager.default.removeItem(at: output)
        }
        let writer = try AVAudioFile(forWriting: output, settings: fileSettings,
                                     commonFormat: .pcmFormatFloat32, interleaved: false)
        defer { writer.close() }
        let outCapacity = blockFrames + AVAudioFrameCount(n)
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: outCapacity) else {
            throw AudioEffectsRendererError.cannotCreateBuffer
        }
        var streams: [AudioEffectsDenoiseChannel] = []
        for _ in 0..<channels {
            streams.append(AudioEffectsDenoiseChannel(n: n, hop: hop, bins: halfN))
        }
        let over: Float = 1 + 2 * nr
        let residual: Float = 1 - nr
        let floorGain: Float = 0.1 + 0.9 * residual * residual
        var written = 0
        var finished = false

        while !finished {
            if Task.isCancelled { throw CancellationError() }
            try file.read(into: buffer, frameCount: blockFrames)
            let count = Int(buffer.frameLength)
            if count == 0 { finished = true }
            if let data = buffer.floatChannelData {
                for c in 0..<channels {
                    if count > 0 {
                        streams[c].input.append(contentsOf: UnsafeBufferPointer(start: data[c], count: count))
                    }
                    processChannel(streams[c], profile: profiles[c], over: over, floorGain: floorGain,
                                   finalLength: length, flush: finished)
                }
            } else {
                finished = true
            }
            var ready = Int.max
            for stream in streams { ready = min(ready, stream.pending.count) }
            if ready > 0 && ready != Int.max {
                try write(streams, count: ready, to: writer, using: outBuffer)
                written += ready
            }
        }

        // 不足分(通常は無い)は無音で埋めて長さをそろえる
        if written < length {
            var remaining = length - written
            guard let data = outBuffer.floatChannelData else { return }
            while remaining > 0 {
                let chunk = min(remaining, Int(outBuffer.frameCapacity))
                for c in 0..<channels {
                    data[c].update(repeating: 0, count: chunk)
                }
                outBuffer.frameLength = AVAudioFrameCount(chunk)
                try writer.write(from: outBuffer)
                remaining -= chunk
            }
        }
    }

    /// 溜まった入力を処理できるだけ処理し、確定した出力を pending に移す
    private func processChannel(_ channel: AudioEffectsDenoiseChannel, profile: [Float], over: Float,
                                floorGain: Float, finalLength: Int, flush: Bool) {
        if flush {
            channel.input.append(contentsOf: [Float](repeating: 0, count: n))
        }
        if channel.output.count < channel.input.count {
            channel.output.append(contentsOf: [Float](repeating: 0, count: channel.input.count - channel.output.count))
        }
        while channel.nextFrame + n <= channel.base + channel.input.count {
            let offset = channel.nextFrame - channel.base
            let nyquist: Float = channel.input.withUnsafeBufferPointer { pointer -> Float in
                guard let baseAddress = pointer.baseAddress else { return 0 }
                return forward(baseAddress + offset)
            }
            applyGains(profile: profile, nyquistMagnitude: nyquist, over: over, floorGain: floorGain,
                       previous: &channel.previousGains)
            channel.output.withUnsafeMutableBufferPointer { pointer in
                if let baseAddress = pointer.baseAddress {
                    inverseAdd(into: baseAddress + offset)
                }
            }
            channel.nextFrame += hop
        }

        // 絶対位置 [emitted, nextFrame) は確定。先頭の詰め物(n − hop)を除いた元の位置に対応させる
        let padding = n - hop
        let lower = max(channel.emitted, padding)
        let upper = min(channel.nextFrame, padding + finalLength)
        if upper > lower {
            let from = lower - channel.base
            let to = upper - channel.base
            if from >= 0 && to <= channel.output.count {
                channel.pending.append(contentsOf: channel.output[from..<to])
            }
        }
        channel.emitted = max(channel.emitted, channel.nextFrame)

        // 使い終わった先頭を捨てる
        let drop = channel.nextFrame - channel.base
        if drop > 0 && drop <= channel.input.count && drop <= channel.output.count {
            channel.input.removeFirst(drop)
            channel.output.removeFirst(drop)
            channel.base = channel.nextFrame
        }
    }

    private func write(_ streams: [AudioEffectsDenoiseChannel], count: Int, to file: AVAudioFile,
                       using buffer: AVAudioPCMBuffer) throws {
        var remaining = count
        while remaining > 0 {
            let chunk = min(remaining, Int(buffer.frameCapacity))
            guard let data = buffer.floatChannelData else { return }
            for (c, stream) in streams.enumerated() {
                stream.pending.withUnsafeBufferPointer { pointer in
                    if let baseAddress = pointer.baseAddress {
                        data[c].update(from: baseAddress, count: chunk)
                    }
                }
                stream.pending.removeFirst(chunk)
            }
            buffer.frameLength = AVAudioFrameCount(chunk)
            try file.write(from: buffer)
            remaining -= chunk
        }
    }
}

/// 簡易ノイズゲート(RMS がしきい値未満の区間の音量を下げる)
private final class AudioEffectsNoiseGate {
    private let thresholdLinear: Float
    private let floorGain: Float
    private let attack: Float
    private let release: Float
    private var gain: Float = 1

    init(amount: Double, sampleRate: Double) {
        let a = Float(min(max(amount, 0), 1))
        let thresholdDB: Float = -62 + 24 * a      // -62 ... -38 dBFS
        thresholdLinear = powf(10, thresholdDB / 20)
        floorGain = 1 - 0.85 * a
        let rate = Float(max(8000, sampleRate))
        attack = 1 - expf(-1 / (rate * 0.005))
        release = 1 - expf(-1 / (rate * 0.08))
    }

    func process(_ buffer: AVAudioPCMBuffer) {
        guard !buffer.format.isInterleaved, let data = buffer.floatChannelData else { return }
        let n = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        guard n > 0, channels > 0 else { return }
        let block = 128
        var i = 0
        while i < n {
            let end = min(n, i + block)
            var sum: Float = 0
            for c in 0..<channels {
                let p = data[c]
                for j in i..<end {
                    sum += p[j] * p[j]
                }
            }
            let rms = sqrtf(sum / Float((end - i) * channels))
            let target: Float = rms < thresholdLinear ? floorGain : 1
            for j in i..<end {
                let coefficient = target > gain ? attack : release
                gain += (target - gain) * coefficient
                for c in 0..<channels {
                    data[c][j] *= gain
                }
            }
            i = end
        }
    }
}
