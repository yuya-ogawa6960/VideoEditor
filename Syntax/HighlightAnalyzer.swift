import Foundation
import AVFoundation
import Accelerate
import CoreImage
import CoreVideo
import Vision
import SoundAnalysis

// =====================================================================
// 自動ハイライト解析(おまかせ編集の材料)。
//
// クリップごとに 0.25 秒刻みの特徴量を作り、重み付き合計に「画の質」を掛けてスコアにする:
//   - 音量   : 16 kHz モノラルの 50 ms 窓 RMS(作品全体の 95 パーセンタイルで正規化し、
//              クリップ内の 95 パーセンタイルでの正規化を少しだけ混ぜる)
//   - 会話   : RMS がノイズ床を超え、ゼロ交差率が声の範囲にある窓の割合 × 音量の揺らぎ。
//              字幕があればその区間は 1 とする
//   - 動き   : 320 px・4 コマ/秒のコマで、画面全体のずれ(手ぶれ・パン)を打ち消した後に残る差
//              = 写っているものの動き(ShotQuality.swift)。作品全体の 90 パーセンタイルで正規化
//   - 顔     : 1 コマ/秒の VNDetectFaceRectanglesRequest(人数と大きさ)
//   - 画     : 2 秒に 1 コマ、顔検出と同じコマで「映したいものが映っているか」を見る。
//              Vision の美しさスコア(記録用の画は 0)+ 景色(空・海・山・街並みなど)
//              + 笑顔(CIDetector)+ カメラ目線で話す大きな顔(正面向き)の加点。
//              誰も話していない景色や表情のいい場面も選ばれるようにするため
//   - 作り方 : 「グルメ」「ペット」などの作り方を選んだときだけ、料理・動物・景色が映っている度合い(画と同じコマの分類)
//   - 画の質 : 手ぶれ(画面全体のずれが細かく行ったり来たりする)、速いパン・振り回し、
//              ピンぼけ(ラプラシアンの分散)、暗すぎ・白とび、素材の最初と最後の 0.7 秒
//              (カメラを構える・下ろす所)を減点する(掛け算)
// スタイルの目安の 0.7〜1.4 倍の長さの窓を 0.25 秒刻みで動かし、動きの少ない所で始まり・終わる窓を
// 少し優先して、重ならないように選ぶ。会話の途中で切れないよう前後に少し伸ばす。
// 最後に、作品全体で似た画(VNFeaturePrint・色と明暗の配置)の候補は点数の高い方だけ残す。
// 戻り値はクリップ順・開始時刻順。時刻は元素材上の秒。
// progress は 0...1 をバックグラウンドのスレッドから呼ぶことがある。
// =====================================================================

enum HighlightAnalyzer {
    static let analysisFPS: Double = 4
    static let frameDimension = 320
    /// 特徴量の刻み(1 秒あたりのマス数 = 0.25 秒刻み)
    private static let binsPerSecond = 4
    private static let audioSampleRate: Double = 16_000
    /// 50 ms
    private static let audioWindow = 800
    /// 素材の最初と最後の、カメラを構える・下ろす所として減点する長さ(秒)
    private static let edgeSeconds = 0.7

    private struct Weights {
        var loud: Double
        var speech: Double
        var motion: Double
        var face: Double
        /// 画のよさ(景色・表情・カメラ目線)
        var visual: Double
        /// 優先して選ぶもの(料理・動物・景色)が映っているか。頼まれていなければ 0
        var subject: Double = 0
    }

    /// 画のよさの中で何が効いたか(理由の文に使う)
    private enum VisualKind: Int {
        case none = 0
        case scenery = 1
        case expression = 2
        case toCamera = 3
    }

    /// 0.25 秒ごとの特徴量(すべて同じ長さ bins)
    private struct ClipFeatures {
        var bins: Int
        var hasAudio = false
        var hasVideo = false
        /// 平均 RMS(正規化前。作品全体でそろえるため)
        var loudRaw: [Double]
        var speech: [Double]
        /// 写っているものの動き(画面全体のずれを打ち消した後の輝度差。正規化前)
        var motionRaw: [Double]
        /// 手ぶれ 0...1
        var shake: [Double]
        /// 速いパン・振り回し 0...1
        var whip: [Double]
        /// ラプラシアンの分散(測れなかったマスは -1)
        var sharpness: [Double]
        /// 暗すぎ・白とび 0...1
        var exposure: [Double]
        var face: [Double]
        var visual: [Double]
        var visualKind: [VisualKind]
        /// 優先して選ぶもの(料理・動物・景色)が映っている度合い 0...1
        var subject: [Double]
        /// 似た画を見分けるための特徴(そのマスで最初に見たコマ)
        var descriptors: [ShotDescriptor?]
        /// 2 秒に 1 コマの VNFeaturePrint(マスの番号つき)
        var prints: [(bin: Int, print: VNFeaturePrintObservation)]

        init(bins: Int) {
            let n = max(1, bins)
            self.bins = n
            loudRaw = [Double](repeating: 0, count: n)
            speech = [Double](repeating: 0, count: n)
            motionRaw = [Double](repeating: 0, count: n)
            shake = [Double](repeating: 0, count: n)
            whip = [Double](repeating: 0, count: n)
            sharpness = [Double](repeating: -1, count: n)
            exposure = [Double](repeating: 0, count: n)
            face = [Double](repeating: 0, count: n)
            visual = [Double](repeating: 0, count: n)
            visualKind = [VisualKind](repeating: .none, count: n)
            subject = [Double](repeating: 0, count: n)
            descriptors = [ShotDescriptor?](repeating: nil, count: n)
            prints = []
        }
    }

    /// 解析済みのクリップ
    private struct AnalyzedClip {
        var index: Int
        var clip: Clip
        var features: ClipFeatures
    }

    /// 作品全体でそろえるための基準
    private struct ProjectNorm {
        var loudP95: Double
        var motionP90: Double
        /// 2 件目以降の窓に求める最低点(作品全体のマスの点数の中央値から)
        var scoreFloor: Double
        /// これより大きい音なら「音が盛り上がる」と言える(ずっと同じ大きさの雑音では言わない)
        var loudPeak: Double
    }

    /// マスごとの点数
    private struct BinScores {
        var score: [Double]
        /// 0 音量 / 1 会話 / 2 動き / 3 顔 / 4 画 / 5 優先して選ぶもの / 6 目立つものなし(noReason)
        var dominant: [Int]
        /// 正規化した動き 0...1(切れ目の選び方に使う)
        var motion: [Double]
    }

    /// 似た画の取り除き前の候補
    private struct Candidate {
        var clipIndex: Int
        var segment: HighlightSegment
        /// 窓の中の会話の平均(話している所どうしは画が似ていても別の内容なので残す)
        var speech: Double
        var descriptor: ShotDescriptor?
        var print: VNFeaturePrintObservation?
    }

    // MARK: - 公開 API

    /// このクリップの音が作品の中で聞こえるか。音を消した・音量 0 のクリップは、リンクを解除した音声(同じ素材)が
    /// 残っているときだけ。聞こえない音を「見どころ」の理由にしないため
    static func isHeard(_ clip: Clip, in snapshot: ProjectSnapshot) -> Bool {
        guard clip.hasAudio, !clip.isStill else { return false }
        if !clip.isMuted, clip.audio.volume > 0.001, snapshot.audio.originalVolume > 0.001 { return true }
        return !AICutPrivacy.keptAudio(of: clip, narration: snapshot.narration).isEmpty
    }

    static func analyze(snapshot: ProjectSnapshot, settings: AutoEditSettings,
                        progress: ((Double) -> Void)?) async throws -> [HighlightSegment] {
        let clips = snapshot.clips
        guard !clips.isEmpty else { return [] }

        var timelineStarts: [Double] = []
        var cursor = 0.0
        for clip in clips {
            timelineStarts.append(cursor)
            cursor += clip.outputDuration
        }

        // 1) クリップごとに特徴量を集める(点数はまだ付けない。作品全体でそろえてから付ける)
        var stills: [Candidate] = []
        var analyzed: [AnalyzedClip] = []
        let total = Double(clips.count)
        // 最後の 3% は似た画の取り除きの分
        let scanShare = 0.97
        for (index, clip) in clips.enumerated() {
            try Task.checkCancellation()
            let base = scanShare * Double(index) / total
            let share = scanShare / total

            if clip.isStill {
                let length = min(clip.trimmedDuration, 5)
                if length > 0.2 {
                    let segment = HighlightSegment(clipID: clip.id, start: clip.startTime,
                                                   end: clip.startTime + length, score: 0.4, reason: String(localized: "写真"))
                    stills.append(Candidate(clipIndex: index, segment: segment, speech: 0, descriptor: nil, print: nil))
                }
                progress?(base + share)
                continue
            }

            let duration = clip.trimmedDuration
            guard duration > 0.3 else { continue }
            let bins = Int((duration * Double(binsPerSecond)).rounded(.up))
            var features = ClipFeatures(bins: bins)

            if isHeard(clip, in: snapshot) {
                do {
                    let audio = try await analyzeAudio(clip: clip, bins: features.bins) { fraction in
                        progress?(base + share * 0.3 * fraction)
                    }
                    features.loudRaw = audio.loud
                    features.speech = audio.speech
                    features.hasAudio = true
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // 音声が読めないときは音の特徴量なしで続ける
                }
            }
            applySubtitles(snapshot.subtitles, clip: clip, timelineStart: timelineStarts[index], into: &features)

            do {
                let video = try await analyzeVideo(clip: clip, bins: features.bins, subject: settings.planHints?.subject) { fraction in
                    progress?(base + share * (0.3 + 0.7 * fraction))
                }
                features.motionRaw = video.motion
                features.shake = video.shake
                features.whip = video.whip
                storeCutCosts(whip: video.whip, shake: video.shake, for: clip)
                storeMotion(video.motion, for: clip)
                features.sharpness = video.sharpness
                features.exposure = video.exposure
                features.face = video.face
                features.visual = video.visual
                features.visualKind = video.visualKind
                features.subject = video.subject
                features.descriptors = video.descriptors
                features.prints = video.prints
                features.hasVideo = true
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // 映像が読めないときは音声だけで評価する
            }
            try Task.checkCancellation()

            analyzed.append(AnalyzedClip(index: index, clip: clip, features: features))
            progress?(base + share)
        }

        // 2) 作品全体の基準(暗いクリップ・静かなクリップの「その中でいちばん」が、
        //    よいクリップのいちばんと同じ点にならないように)
        var loudPool: [Double] = []
        var motionPool: [Double] = []
        for item in analyzed {
            if item.features.hasAudio { loudPool.append(contentsOf: item.features.loudRaw) }
            if item.features.hasVideo { motionPool.append(contentsOf: item.features.motionRaw) }
        }
        let loudP95 = max(0.003, ShotQuality.percentile(loudPool, 0.95, fallback: 0.003))
        var norm = ProjectNorm(loudP95: loudP95,
                               motionP90: max(1.0, ShotQuality.percentile(motionPool, 0.9, fallback: 1.0)),
                               scoreFloor: 0,
                               loudPeak: max(0.01, 0.5 * loudP95, 1.3 * ShotQuality.percentile(loudPool, 0.5, fallback: 0)))
        let w = weights(for: settings)
        var scored: [(item: AnalyzedClip, scores: BinScores)] = []
        var scorePool: [Double] = []
        for item in analyzed {
            let s = binScores(clip: item.clip, features: item.features, weights: w, norm: norm)
            scorePool.append(contentsOf: s.score)
            scored.append((item: item, scores: s))
        }
        norm.scoreFloor = 0.8 * ShotQuality.percentile(scorePool, 0.5, fallback: 0)

        // 3) クリップごとに窓を選ぶ
        var candidates: [Candidate] = stills
        for entry in scored {
            try Task.checkCancellation()
            candidates.append(contentsOf: segments(for: entry.item.clip, clipIndex: entry.item.index,
                                                   features: entry.item.features, scores: entry.scores,
                                                   settings: settings, norm: norm))
        }

        // 4) 似た画の候補は点数の高い方だけ残す
        let kept = removeDuplicates(candidates, target: settings.targetDuration)
        progress?(1)
        return kept
            .sorted { a, b in
                a.clipIndex != b.clipIndex ? a.clipIndex < b.clipIndex : a.segment.start < b.segment.start
            }
            .map { $0.segment }
    }

    // MARK: - 音声

    // MARK: - 話している区間(切ってはいけない所)

    private static let voiceLock = NSLock()
    /// 声の区間と、そのとき解析した素材と範囲(元素材上の秒)。
    /// 解析したあとでトリミングを広げたクリップは、広げた所が「声なし」に見えないよう解析し直す
    private struct VoiceEntry {
        var runs: [ClosedRange<Double>]
        /// 音の分類で確かめる前の、声らしい音の区間(端は、音が続く所まで広げてある)。runs の区間を含む
        var sound: [ClosedRange<Double>]
        /// 音のない所(0.1 秒以上。背景の雑音だけの所も入る)
        var quiet: [ClosedRange<Double>] = []
        /// 音の分類で、はっきり話し声と分かった所(笑い声・歌は入れない)。分類できない端末では nil
        var talking: [ClosedRange<Double>]? = nil
        var url: URL
        var lower: Double
        var upper: Double
    }
    private static var voiceCache: [UUID: VoiceEntry] = [:]

    /// 最後の解析で見つけた、クリップの中で声が続いている区間(元素材上の秒)。未解析なら空
    static func voiceRuns(for clipID: UUID) -> [ClosedRange<Double>] {
        voiceLock.lock()
        defer { voiceLock.unlock() }
        return voiceCache[clipID]?.runs ?? []
    }

    /// 声かもしれない音の区間(元素材上の秒)。音量と声の特徴で見つけた区間で、音の分類では声と決めきれなかった所も入る。
    /// 語頭・語尾の子音(「す」「し」など)まで入るよう、端は音が続く所まで広げてある。未解析なら空
    static func soundRuns(for clipID: UUID) -> [ClosedRange<Double>] {
        voiceLock.lock()
        defer { voiceLock.unlock() }
        return voiceCache[clipID]?.sound ?? []
    }

    /// 音のない所(元素材上の秒。0.1 秒以上、0.05 秒刻み)。話の「ひと息」を区切るのに使う(SpokenTidy)。未解析なら空。
    /// soundRuns は 0.35 秒までの切れ目をつないであるので、言葉と言葉の間の短い間はこちらで見る
    static func quietRuns(for clipID: UUID) -> [ClosedRange<Double>] {
        voiceLock.lock()
        defer { voiceLock.unlock() }
        return voiceCache[clipID]?.quiet ?? []
    }

    /// はっきり話し声と分かった所(元素材上の秒)。voiceRuns は、少しでも話し声の入った音をひと続きに残すので、
    /// 話のあとの物音まで入る。こちらは話し声のあった 1 秒ごとの窓だけ(字幕の抜けを探すのに使う。MissedSpeech)。
    /// まだ解析していない・音の分類が使えないときは nil
    static func talkingRuns(for clipID: UUID) -> [ClosedRange<Double>]? {
        voiceLock.lock()
        defer { voiceLock.unlock() }
        return voiceCache[clipID]?.talking
    }

    /// このクリップで人が話していると見てよいか(声と確かめられた区間が 1.5 秒以上あり、声らしい音の 15% 以上)。
    /// 音の分類は、はっきり話している文でも声と決めきれないことがある。1.12.137 までは、そういう所を
    /// 話していない所として扱い、言葉の途中で切っていた
    static func hasLikelySpeech(for clipID: UUID) -> Bool {
        voiceLock.lock()
        defer { voiceLock.unlock() }
        guard let entry = voiceCache[clipID] else { return false }
        return likelySpeech(entry)
    }

    /// voiceLock を持った状態で呼ぶ
    private static func likelySpeech(_ entry: VoiceEntry) -> Bool {
        let sure = entry.runs.reduce(0.0) { $0 + ($1.upperBound - $1.lowerBound) }
        let all = entry.sound.reduce(0.0) { $0 + ($1.upperBound - $1.lowerBound) }
        return sure >= 1.5 && sure >= all * 0.15
    }

    /// その途中に切れ目を置いてはいけない音の区間(元素材上の秒。始まりの順。1 つずつ。ひと続きの話としてつなぐ
    /// 区間は utteranceRuns)。人が話しているクリップでは声かもしれない音の全部、
    /// それ以外のクリップ(風・車・音楽だけなど)では、声と確かめられた区間だけ。
    /// 45 秒より長く鳴り続ける音は、話ではなく曲や人ごみの音(話なら息つぎがある)なので、
    /// そこは声と確かめられた所だけにする(全部を守ると、そのクリップをどこでも切れなくなる)
    static func protectedRuns(for clipID: UUID) -> [ClosedRange<Double>] {
        voiceLock.lock()
        defer { voiceLock.unlock() }
        guard let entry = voiceCache[clipID] else { return [] }
        guard likelySpeech(entry) else { return entry.runs }
        var result: [ClosedRange<Double>] = []
        for run in entry.sound {
            if run.upperBound - run.lowerBound <= 45 {
                result.append(run)
            } else {
                result.append(contentsOf: entry.runs.filter {
                    $0.lowerBound >= run.lowerBound - 0.01 && $0.upperBound <= run.upperBound + 0.01
                })
            }
        }
        return result.sorted { $0.lowerBound < $1.lowerBound }
    }

    /// ひと続きの話として守る区間(元素材上の秒。始まりの順)。人が話しているクリップでは utterances で選んだ音、
    /// それ以外のクリップ(風・車・音楽だけなど)では、声と確かめられた区間だけ
    static func utteranceRuns(for clipID: UUID) -> [ClosedRange<Double>] {
        voiceLock.lock()
        defer { voiceLock.unlock() }
        guard let entry = voiceCache[clipID] else { return [] }
        guard likelySpeech(entry) else { return entry.runs }
        return utterances(sound: entry.sound, confirmed: entry.runs)
    }

    /// 人が話しているクリップで、ひと続きの話として守る区間を、声かもしれない音(sound)と声と確かめられた区間
    /// (confirmed)から選ぶ。
    ///  ・入れる: 声と確かめられた所のある音。確かめられなくても 0.6 秒以上続く音(音の分類は、はっきり話している
    ///    文でも声と決めきれないことがある。語頭・語尾の子音まで入るよう、音の区間をそのまま使う)
    ///  ・入れない: 0.6 秒より短くて確かめられなかった音(ピッという音・足音・物音)。前はこれも入れていて、
    ///    短い音が次の話までつながり、1 カットが何十秒にもなっていた。その途中で切らないことだけを守る(protectedRuns)
    ///  ・15 秒より長い音は、声と確かめられた所が 3 分の 1 以上のときだけ(曲や人ごみに声が少し重なった所は、
    ///    確かめられた区間そのもの。周りの音で間が埋まった話は、間の分だけ確かめられた割合が下がるので、
    ///    半分までは求めない)。45 秒より長く鳴り続ける音も、確かめられた区間そのもの
    static func utterances(sound: [ClosedRange<Double>], confirmed: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        var result: [ClosedRange<Double>] = []
        var used = [Bool](repeating: false, count: confirmed.count)
        for run in sound {
            let length = run.upperBound - run.lowerBound
            guard length <= 45 else { continue }
            var inside: [Int] = []
            var sure = 0.0
            for (k, voice) in confirmed.enumerated() {
                let overlap = min(voice.upperBound, run.upperBound) - max(voice.lowerBound, run.lowerBound)
                if overlap > 0.05 {
                    inside.append(k)
                    sure += overlap
                }
            }
            let isUtterance: Bool
            if length > 15 {
                isUtterance = sure >= length / 3
            } else {
                isUtterance = !inside.isEmpty || length >= 0.6
            }
            guard isUtterance else { continue }
            result.append(run)
            for k in inside { used[k] = true }
        }
        for (k, voice) in confirmed.enumerated() where !used[k] { result.append(voice) }
        return result.sorted { $0.lowerBound < $1.lowerBound }
    }

    /// SpeechGuard のために、声の区間がまだ無いクリップだけ音声を解析する
    /// (「見どころを探す」を先に済ませて解析を飛ばすとき、アプリを開き直したあとなど)
    static func ensureVoiceRuns(snapshot: ProjectSnapshot, progress: ((Double) -> Void)?) async throws {
        let pending = snapshot.clips.filter {
            $0.hasAudio && !$0.isStill && $0.trimmedDuration > 0.3 && !hasVoiceAnalysis(for: $0)
        }
        guard !pending.isEmpty else { return }
        for (i, clip) in pending.enumerated() {
            try Task.checkCancellation()
            let bins = Int((clip.trimmedDuration * Double(binsPerSecond)).rounded(.up))
            do {
                _ = try await analyzeAudio(clip: clip, bins: bins) { _ in }
            } catch {
                // 止めたときの失敗は、どの形でも「止めた」にする(読めなかったことにすると、声が無いと覚えてしまう)
                try Task.checkCancellation()
                if error is CancellationError { throw error }
                // 音声が読めないクリップはガードなしで続ける
            }
            progress?(Double(i + 1) / Double(pending.count))
        }
    }

    /// カットの切れ目に向かない度合い(0.25 秒ごと。カメラを大きく振っている所 1、揺れている所 0.5 まで)。
    /// 自動編集が切れ目を選ぶときに使う(振っている途中・揺れている所で切らない)
    private struct CutCostEntry {
        var start: Double
        var costs: [Double]
    }
    private static var cutCostCache: [UUID: CutCostEntry] = [:]

    private static func storeCutCosts(whip: [Double], shake: [Double], for clip: Clip) {
        let n = min(whip.count, shake.count)
        guard n > 0 else { return }
        var costs = [Double](repeating: 0, count: n)
        for b in 0..<n {
            costs[b] = clamp01(whip[b]) + 0.5 * clamp01(shake[b])
        }
        voiceLock.lock()
        cutCostCache[clip.id] = CutCostEntry(start: clip.startTime, costs: costs)
        voiceLock.unlock()
    }

    /// 元素材の t 秒で切ったときの向かなさ(0 = 静かな画、1.5 まで)。映像を解析していなければ nil
    static func cutCost(clipID: UUID, at t: Double) -> Double? {
        voiceLock.lock()
        defer { voiceLock.unlock() }
        guard let entry = cutCostCache[clipID], !entry.costs.isEmpty else { return nil }
        let b = Int(((t - entry.start) * Double(binsPerSecond)).rounded(.down))
        return entry.costs[min(max(0, b), entry.costs.count - 1)]
    }

    /// clip: 解析したときのクリップ(素材と startTime〜endTime を一緒に覚える)
    private static func storeVoiceRuns(_ runs: [ClosedRange<Double>], sound: [ClosedRange<Double>],
                                       quiet: [ClosedRange<Double>], talking: [ClosedRange<Double>]?, for clip: Clip) {
        voiceLock.lock()
        voiceCache[clip.id] = VoiceEntry(runs: runs, sound: sound, quiet: quiet, talking: talking, url: clip.url,
                                         lower: clip.startTime, upper: clip.endTime)
        voiceLock.unlock()
    }

    /// 話した言葉を読んで分かった、声の区間から漏れていた短い音(SpokenTidy.spokenIslands)を、声の区間に足す。
    /// 同じ素材の記録すべてに足す(あとで分けた切れ端が、どの記録を引き継ぐかは決まっていない。hasVoiceAnalysis)
    static func addSpoken(_ ranges: [ClosedRange<Double>], for clipID: UUID) {
        guard !ranges.isEmpty else { return }
        voiceLock.lock()
        defer { voiceLock.unlock() }
        guard let url = voiceCache[clipID]?.url else { return }
        for (id, entry) in voiceCache where entry.url == url {
            let inside = ranges.filter { $0.lowerBound >= entry.lower - 0.05 && $0.upperBound <= entry.upper + 0.05 }
            guard !inside.isEmpty else { continue }
            var wider = entry
            wider.sound = joined(entry.sound + inside)
            wider.runs = joined(entry.runs + inside)
            voiceCache[id] = wider
        }
    }

    /// 重なり・すき間 0.05 秒までをつないだ区間(始まりの順)
    private static func joined(_ list: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        var result: [ClosedRange<Double>] = []
        for range in list.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = result.last, range.lowerBound <= last.upperBound + 0.05 {
                result[result.count - 1] = last.lowerBound...max(last.upperBound, range.upperBound)
            } else {
                result.append(range)
            }
        }
        return result
    }

    /// 写っているものの動きの大きさ(0.25 秒ごと)と、測ったときのクリップの始まり(元素材の秒)
    private static var motionCache: [UUID: (start: Double, values: [Double])] = [:]

    private static func storeMotion(_ values: [Double], for clip: Clip) {
        voiceLock.lock()
        motionCache[clip.id] = (start: clip.startTime, values: values)
        voiceLock.unlock()
    }

    /// from〜to(元素材の秒)で動いている所(QuietAction.movingParts)。映像を解析していなければ空
    static func movingParts(for clipID: UUID, from: Double, to: Double) -> [ClosedRange<Double>] {
        voiceLock.lock()
        let entry = motionCache[clipID]
        voiceLock.unlock()
        guard let entry, to > from else { return [] }
        let perSecond = Double(binsPerSecond)
        let first = max(0, Int(((from - entry.start) * perSecond).rounded(.down)))
        let last = min(entry.values.count, Int(((to - entry.start) * perSecond).rounded(.up)))
        guard last > first else { return [] }
        return QuietAction.movingParts(Array(entry.values[first..<last]), start: entry.start + Double(first) / perSecond)
    }

    /// 声の解析を済ませたか(声が無かったクリップも、解析済みなら何度も解析し直さない)
    static func hasVoiceAnalysis(for clipID: UUID) -> Bool {
        voiceLock.lock()
        defer { voiceLock.unlock() }
        return voiceCache[clipID] != nil
    }

    /// いまのクリップの範囲(startTime〜endTime)を、同じ素材で解析済みか。
    /// 解析したあとでトリミングを広げた・素材が変わったときは false(解析し直す)
    ///
    /// 同じ素材の同じ範囲を別のクリップで解析済みなら、その結果をこのクリップでも使う。おまかせ編集で分けた切れ端は
    /// ID が新しく、前は切れ端ごとに解析し直していた(短い切れ端の中だけで雑音の大きさを決めるので、
    /// 声の判定が元のクリップとずれ、時間もかかっていた)
    static func hasVoiceAnalysis(for clip: Clip) -> Bool {
        voiceLock.lock()
        defer { voiceLock.unlock() }
        func covers(_ entry: VoiceEntry) -> Bool {
            entry.url == clip.url
                && entry.lower <= clip.startTime + 0.05
                && entry.upper >= clip.endTime - 0.05
        }
        if let entry = voiceCache[clip.id], covers(entry) { return true }
        let candidates = voiceCache.values.filter { covers($0) }
        guard let widest = candidates.max(by: { ($0.upper - $0.lower) < ($1.upper - $1.lower) }) else { return false }
        voiceCache[clip.id] = widest
        return true
    }

    /// bins: 0.25 秒のマスの数。loud は正規化前の平均 RMS、speech は 0...1
    private static func analyzeAudio(clip: Clip, bins: Int,
                                     progress: @escaping (Double) -> Void) async throws -> (loud: [Double], speech: [Double]) {
        final class Collector {
            var rms: [Float] = []
            var zcr: [Float] = []
            /// 音の分類(話し声か、風・車・音楽などの雑音か)。使えない端末では nil
            var classifier: SNAudioStreamAnalyzer?
            var format: AVAudioFormat?
            var position: AVAudioFramePosition = 0
        }
        let collector = Collector()
        let speechObserver = SpeechClassObserver()
        if let format = AVAudioFormat(standardFormatWithSampleRate: audioSampleRate, channels: 1),
           let request = try? SNClassifySoundRequest(classifierIdentifier: .version1) {
            request.windowDuration = CMTime(seconds: 1.0, preferredTimescale: 600)
            request.overlapFactor = 0.5
            let analyzer = SNAudioStreamAnalyzer(format: format)
            if (try? analyzer.add(request, withObserver: speechObserver)) != nil {
                collector.classifier = analyzer
                collector.format = format
            }
        }
        let splitter = AudioAnalysisFrameSplitter(frameLength: audioWindow)
        let windowLength = vDSP_Length(audioWindow)
        let count = audioWindow
        let start = clip.startTime
        let end = clip.endTime
        let span = max(0.01, end - start)
        let windowsPerSecond = audioSampleRate / Double(audioWindow)

        try await AudioAnalysisPCMReader.stream(url: clip.url, sampleRate: audioSampleRate,
                                                start: start, end: end) { chunk in
            splitter.push(chunk) { frame in
                var rms: Float = 0
                vDSP_rmsqv(frame, 1, &rms, windowLength)
                var crossings = 0
                var previous = frame[0]
                for i in 1..<count {
                    let value = frame[i]
                    if (value >= 0) != (previous >= 0) { crossings += 1 }
                    previous = value
                }
                collector.rms.append(rms)
                collector.zcr.append(Float(crossings) / Float(count))
            }
            // 同じ音を音の分類にも渡す(話し声と雑音を分けるため)
            if let analyzer = collector.classifier, let format = collector.format, !chunk.isEmpty,
               let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(chunk.count)),
               let channel = buffer.floatChannelData?[0] {
                buffer.frameLength = AVAudioFrameCount(chunk.count)
                chunk.withUnsafeBufferPointer { source in
                    if let base = source.baseAddress {
                        memcpy(channel, base, chunk.count * MemoryLayout<Float>.size)
                    }
                }
                analyzer.analyze(buffer, atAudioFramePosition: collector.position)
                collector.position += AVAudioFramePosition(chunk.count)
            }
            let done = Double(collector.rms.count) / windowsPerSecond
            progress(min(1, done / span))
        }

        collector.classifier?.completeAnalysis()
        // 音の分類で話し声と判定された区間(元素材上の秒)。分類できなかったときは nil(音量だけで見る)
        let classifiedSpeech: [ClosedRange<Double>]? = collector.classifier == nil
            ? nil
            : speechObserver.speechRanges(offset: start)

        let n = max(1, bins)
        var loud = [Double](repeating: 0, count: n)
        var speech = [Double](repeating: 0, count: n)
        let rmsValues = collector.rms
        let zcrValues = collector.zcr
        guard rmsValues.count > 1 else { return (loud, speech) }

        let sortedRMS = rmsValues.sorted()
        let lastIndex = sortedRMS.count - 1
        let floorValue = Double(sortedRMS[Int(Double(lastIndex) * 0.2)])
        let speechThreshold = max(floorValue * 2.5, 0.004)

        // 50 ms ごとの声の有無から、声が続いている区間を作る(0.35 秒未満の息つぎはつなぐ)。窓の番号で持つ
        let windowTotal = min(rmsValues.count, zcrValues.count)
        var spans: [(first: Int, last: Int)] = []
        var runStart: Int? = nil
        var lastVoiced = -100
        for i in 0..<windowTotal {
            let voiced = Double(rmsValues[i]) > speechThreshold && zcrValues[i] >= 0.02 && zcrValues[i] <= 0.35
            guard voiced else { continue }
            if let s = runStart {
                if Double(i - lastVoiced) / windowsPerSecond >= 0.35 {
                    spans.append((first: s, last: lastVoiced))
                    runStart = i
                }
            } else {
                runStart = i
            }
            lastVoiced = i
        }
        if let s = runStart { spans.append((first: s, last: lastVoiced)) }
        // 0.25 秒より短い音は声と数えない
        let shortest = Int((0.25 * windowsPerSecond).rounded())
        spans = spans.filter { $0.last + 1 - $0.first >= shortest }
        func seconds(_ first: Int, _ last: Int) -> ClosedRange<Double> {
            (start + Double(first) / windowsPerSecond)...(start + Double(last + 1) / windowsPerSecond)
        }
        var runs: [ClosedRange<Double>] = spans.map { seconds($0.first, $0.last) }

        // 声かもしれない音の区間: 上の区間の端を、音が続く所まで広げる(最大 0.8 秒)。
        // 「す」「し」などの子音は声の特徴(ゼロ交差)から外れるので、語頭・語尾が区間の外に出ていた
        // (「です」の「す」など)。ここは音の分類ではふるい分けない(soundRuns)
        // 「を」「は」のような短くて低い言葉は、声の特徴から外れることが多い。その手前の間(0.3 秒まで)ごと切り落とし
        // ていたので、声らしい高さの音が 0.1 秒以上あれば、そこまで広げる(widened)
        let isLoud = (0..<windowTotal).map { Double(rmsValues[$0]) > speechThreshold }
        let isVoiceLike = (0..<windowTotal).map { isLoud[$0] && zcrValues[$0] >= 0.008 && zcrValues[$0] <= 0.35 }
        var sound: [ClosedRange<Double>] = []
        for span in spans {
            let edges = widened(first: span.first, last: span.last, loud: isLoud, voiceLike: isVoiceLike,
                                windowsPerSecond: windowsPerSecond)
            let wide = seconds(edges.first, edges.last)
            if let previous = sound.last, wide.lowerBound <= previous.upperBound + 0.05 {
                sound[sound.count - 1] = previous.lowerBound...max(previous.upperBound, wide.upperBound)
            } else {
                sound.append(wide)
            }
        }
        // 音量で見つけた声の区間のうち、音の分類でも話し声と判定された所だけを声とする
        // (風・車・水の音・BGM だけの所を声と数えて、切るべき所を残していた)
        if let classifiedSpeech {
            runs = runs.filter { run in
                let length = run.upperBound - run.lowerBound
                var overlap = 0.0
                for s in classifiedSpeech {
                    let lo = max(run.lowerBound, s.lowerBound)
                    let hi = min(run.upperBound, s.upperBound)
                    if hi > lo { overlap += hi - lo }
                }
                return overlap >= min(0.4, length * 0.3)
            }
        }
        // 音のない所(2 窓 = 0.1 秒以上)
        var quietRuns: [ClosedRange<Double>] = []
        var quietStart: Int? = nil
        for i in 0...windowTotal {
            if i < windowTotal, Double(rmsValues[i]) <= speechThreshold {
                if quietStart == nil { quietStart = i }
            } else if let first = quietStart {
                if i - first >= 2 { quietRuns.append(seconds(first, i - 1)) }
                quietStart = nil
            }
        }
        let talking = collector.classifier == nil
            ? nil
            : MissedSpeech.overlap(speechObserver.talkingRanges(offset: start), sound)
        storeVoiceRuns(runs, sound: sound, quiet: quietRuns, talking: talking, for: clip)

        let windowsPerBin = windowsPerSecond / Double(binsPerSecond)
        let windowCount = min(rmsValues.count, zcrValues.count)
        for b in 0..<n {
            let lo = Int(Double(b) * windowsPerBin)
            let hi = min(windowCount, Int(Double(b + 1) * windowsPerBin))
            guard hi > lo else { continue }
            let windows = Double(hi - lo)
            var sum = 0.0
            var speechWindows = 0
            for i in lo..<hi {
                let r = Double(rmsValues[i])
                sum += r
                let z = Double(zcrValues[i])
                if r > speechThreshold && z >= 0.02 && z <= 0.35 {
                    speechWindows += 1
                }
            }
            // 正規化は作品全体でそろえてから(binScores)
            loud[b] = sum / windows

            // 音節のリズムで音量が揺れるほど会話らしい(揺れは前後 0.5 秒を含めた 1 秒強で見る)
            let mlo = max(0, Int(Double(b - 2) * windowsPerBin))
            let mhi = min(windowCount, Int(Double(b + 3) * windowsPerBin))
            var modulation = 0.4
            if mhi - mlo >= 2 {
                var dbSum = 0.0
                for i in mlo..<mhi { dbSum += 20 * log10(max(Double(rmsValues[i]), 1e-6)) }
                let spanCount = Double(mhi - mlo)
                let meanDB = dbSum / spanCount
                var variance = 0.0
                for i in mlo..<mhi {
                    let d = 20 * log10(max(Double(rmsValues[i]), 1e-6)) - meanDB
                    variance += d * d
                }
                if sqrt(variance / spanCount) > 3 { modulation = 1.0 }
            }
            speech[b] = Double(speechWindows) / windows * modulation
        }
        return (loud, speech)
    }

    /// 声の区間(窓の番号)の端を、音が続く所まで広げる(片側 0.8 秒まで)。
    ///   - 0.15 秒までの切れ目は、続きとみなす
    ///   - 0.3 秒までの切れ目は、その先に声らしい音(voiceLike)が 0.1 秒以上あって、0.8 秒の中で鳴り終わるときだけ越える
    static func widened(first: Int, last: Int, loud: [Bool], voiceLike: [Bool],
                        windowsPerSecond: Double) -> (first: Int, last: Int) {
        let reach = Int((0.8 * windowsPerSecond).rounded())
        let dip = Int((0.15 * windowsPerSecond).rounded())
        let far = Int((0.3 * windowsPerSecond).rounded())
        let shortest = max(1, Int((0.1 * windowsPerSecond).rounded()))
        func edge(from origin: Int, step: Int) -> Int {
            var edge = origin
            var quiet = 0
            var k = origin + step
            while k >= 0, k < loud.count, abs(k - origin) <= reach, quiet <= far {
                if loud[k] {
                    if quiet > dip {
                        var end = k
                        var voices = 0
                        while end >= 0, end < loud.count, loud[end], abs(end - origin) <= reach {
                            if end < voiceLike.count, voiceLike[end] { voices += 1 }
                            end += step
                        }
                        // 鳴り終わらない(曲・物音の続き)・声らしくない音なら、ここまで
                        if abs(end - origin) > reach || voices < shortest { break }
                    }
                    edge = k
                    quiet = 0
                } else {
                    quiet += 1
                }
                k += step
            }
            return edge
        }
        guard first <= last, first >= 0, last < loud.count else { return (first, last) }
        return (edge(from: first, step: -1), edge(from: last, step: 1))
    }

    /// 字幕(出力タイムライン上)がかかっているマスは会話 = 1
    private static func applySubtitles(_ subtitles: [SubtitleCue], clip: Clip, timelineStart: Double,
                                       into features: inout ClipFeatures) {
        guard !subtitles.isEmpty else { return }
        let speed = max(clip.speed, 0.01)
        let timelineEnd = timelineStart + clip.outputDuration
        let perSecond = Double(binsPerSecond)
        for cue in subtitles {
            guard cue.end > timelineStart, cue.start < timelineEnd else { continue }
            let sourceStart = clip.startTime + (max(cue.start, timelineStart) - timelineStart) * speed
            let sourceEnd = clip.startTime + (min(cue.end, timelineEnd) - timelineStart) * speed
            let first = max(0, Int(((sourceStart - clip.startTime) * perSecond).rounded(.down)))
            let last = min(features.bins - 1, Int(((sourceEnd - clip.startTime) * perSecond).rounded(.up)) - 1)
            guard last >= first else { continue }
            for s in first...last {
                features.speech[s] = 1
            }
        }
    }

    // MARK: - 映像

    /// 「カメラ目線」とみなす顔の向き(ラジアン)と大きさ(画面の高さに対する割合)
    private static let frontalYawLimit = 0.35
    private static let toCameraFaceHeight = 0.2

    /// analyzeVideo の結果(すべて 0.25 秒のマスごと)
    private struct VideoFeatures {
        var motion: [Double]
        var shake: [Double]
        var whip: [Double]
        var sharpness: [Double]
        var exposure: [Double]
        var face: [Double]
        var visual: [Double]
        var visualKind: [VisualKind]
        var subject: [Double]
        var descriptors: [ShotDescriptor?]
        var prints: [(bin: Int, print: VNFeaturePrintObservation)]
    }

    /// 1 組のコマの間の、画面全体のずれと残った動き
    private struct FrameMotion {
        var bin: Int
        var dx: Double
        var dy: Double
        var residual: Double
        var atLimit: Bool
    }

    private static func analyzeVideo(clip: Clip, bins: Int, subject: AutoEditSubject? = nil,
                                     progress: @escaping (Double) -> Void) async throws -> VideoFeatures {
        final class VideoState {
            var previous: ShotFrameMetrics?
            var motions: [FrameMotion] = []
            var sharpSum: [Double]
            var exposureSum: [Double]
            var metricCount: [Int]
            var descriptors: [ShotDescriptor?]
            var faceScore: [Double]
            var faceSampled: [Bool]
            var visual: [Double]
            var visualKind: [VisualKind]
            var subject: [Double]
            var visualSampled: [Bool]
            var prints: [(bin: Int, print: VNFeaturePrintObservation)] = []
            var frameIndex = 0
            var lastVisualTime = -100.0
            let faceRequest = VNDetectFaceRectanglesRequest()
            let aestheticRequest = VNCalculateImageAestheticsScoresRequest()
            let classifyRequest = VNClassifyImageRequest()
            let printRequest = VNGenerateImageFeaturePrintRequest()
            init(bins: Int) {
                sharpSum = [Double](repeating: 0, count: bins)
                exposureSum = [Double](repeating: 0, count: bins)
                metricCount = [Int](repeating: 0, count: bins)
                descriptors = [ShotDescriptor?](repeating: nil, count: bins)
                faceScore = [Double](repeating: 0, count: bins)
                faceSampled = [Bool](repeating: false, count: bins)
                visual = [Double](repeating: 0, count: bins)
                visualKind = [VisualKind](repeating: .none, count: bins)
                subject = [Double](repeating: 0, count: bins)
                visualSampled = [Bool](repeating: false, count: bins)
            }
        }
        let n = max(1, bins)
        let state = VideoState(bins: n)
        let start = clip.startTime
        let end = clip.endTime
        let span = max(0.01, end - start)
        let faceEvery = max(1, Int(analysisFPS.rounded()))
        let perSecond = Double(binsPerSecond)

        try await AnalysisFrameReader.readFrames(url: clip.url, start: start, end: end, fps: analysisFPS,
                                                 maxDimension: frameDimension) { buffer, time in
            let bin = min(n - 1, max(0, Int((time - start) * perSecond)))

            // 画の質と動き(CPU だけの軽い計算)
            if let metrics = ShotQuality.measure(buffer) {
                if let previous = state.previous, let shift = ShotQuality.shift(from: previous, to: metrics) {
                    state.motions.append(FrameMotion(bin: bin, dx: shift.dx, dy: shift.dy,
                                                     residual: shift.residual, atLimit: shift.atLimit))
                }
                state.previous = metrics
                state.sharpSum[bin] += metrics.sharpness
                state.exposureSum[bin] += exposurePenalty(metrics)
                state.metricCount[bin] += 1
                if state.descriptors[bin] == nil { state.descriptors[bin] = metrics.descriptor }
            } else {
                state.previous = nil
            }

            if state.frameIndex % faceEvery == 0 {
                // 顔は 1 秒に 1 回。画のよさ(美しさ・景色)と似た画の特徴は 2 秒に 1 回、同じコマで見る
                let sampleVisual = time - state.lastVisualTime >= 1.9
                if sampleVisual { state.lastVisualTime = time }
                let handler = VNImageRequestHandler(cvPixelBuffer: buffer, orientation: .up, options: [:])
                // 顔は単独で先に見る(画のよさの要求が失敗しても顔の結果を落とさないため)
                VisionCompute.prepare([state.faceRequest])
                let performed = (try? handler.perform([state.faceRequest])) != nil
                var visualOK = false
                if sampleVisual {
                    let visualRequests: [VNRequest] = [state.aestheticRequest, state.classifyRequest]
                    VisionCompute.prepare(visualRequests)
                    visualOK = (try? handler.perform(visualRequests)) != nil
                    // 似た画の見分け用(失敗しても他の結果には響かないよう別に実行)
                    VisionCompute.prepare([state.printRequest])
                    if (try? handler.perform([state.printRequest])) != nil,
                       let observation = state.printRequest.results?.first {
                        state.prints.append((bin: bin, print: observation))
                    }
                }

                var largest = 0.0
                var toCamera = false
                if performed {
                    state.faceSampled[bin] = true
                    let faces = state.faceRequest.results ?? []
                    if !faces.isEmpty {
                        for face in faces {
                            let height = Double(face.boundingBox.height)
                            largest = max(largest, height)
                            // 大きな顔がほぼ正面を向いていればカメラに向かって話している(向きが取れないコマは数えない)
                            if height >= toCameraFaceHeight, let yaw = face.yaw?.doubleValue,
                               abs(yaw) <= frontalYawLimit {
                                toCamera = true
                            }
                        }
                        let countScore = min(1.0, Double(faces.count) * 0.6)
                        let sizeScore = min(1.0, max(0.3, largest / 0.12))
                        let score = countScore * sizeScore
                        state.faceScore[bin] = max(state.faceScore[bin], score)
                    }
                }

                if sampleVisual {
                    let labels = visualOK ? (state.classifyRequest.results ?? []) : []
                    let judged = judgeVisual(buffer: buffer,
                                             aesthetic: visualOK ? state.aestheticRequest.results?.first : nil,
                                             labels: labels,
                                             hasFace: largest > 0, toCamera: toCamera)
                    state.visual[bin] = judged.score
                    state.visualKind[bin] = judged.kind
                    if let subject {
                        state.subject[bin] = subject.presence(in: labels.filter { $0.confidence > 0.15 }
                            .map { (name: $0.identifier, confidence: Double($0.confidence)) })
                    }
                    state.visualSampled[bin] = true
                }
            }
            state.frameIndex += 1
            progress(min(1, max(0, (time - start) / span)))
            return true
        }

        // --- 動き・手ぶれ・パン ---
        // コマ組ごとの「ずれの速さの変化」= 手ぶれ(一定の速さのパンは小さい、細かく行ったり来たりすると大きい)
        var residualSum = [Double](repeating: 0, count: n)
        var residualCount = [Int](repeating: 0, count: n)
        var jitterSum = [Double](repeating: 0, count: n)
        var jitterCount = [Int](repeating: 0, count: n)
        var speedSum = [Double](repeating: 0, count: n)
        var speedCount = [Int](repeating: 0, count: n)
        var limitHit = [Bool](repeating: false, count: n)
        var previousMotion: FrameMotion? = nil
        for m in state.motions {
            let b = m.bin
            if m.atLimit {
                // 振り回し: ずれも残りの差も当てにならないので、写っているものの動きには数えない
                limitHit[b] = true
                residualCount[b] += 1
                previousMotion = nil
                continue
            }
            residualSum[b] += m.residual
            residualCount[b] += 1
            speedSum[b] += (m.dx * m.dx + m.dy * m.dy).squareRoot()
            speedCount[b] += 1
            if let p = previousMotion {
                let ax = m.dx - p.dx
                let ay = m.dy - p.dy
                jitterSum[b] += (ax * ax + ay * ay).squareRoot()
                jitterCount[b] += 1
            }
            previousMotion = m
        }

        var motion = [Double](repeating: 0, count: n)
        var motionMeasured = [Bool](repeating: false, count: n)
        var shake = [Double](repeating: 0, count: n)
        var whip = [Double](repeating: 0, count: n)
        for b in 0..<n {
            // 前後 0.5 秒(±2 マス)でならす
            let lo = max(0, b - 2)
            let hi = min(n - 1, b + 2)
            var jSum = 0.0
            var jCount = 0
            var sSum = 0.0
            var sCount = 0
            var hit = false
            for k in lo...hi {
                jSum += jitterSum[k]
                jCount += jitterCount[k]
                sSum += speedSum[k]
                sCount += speedCount[k]
                if abs(k - b) <= 1 && limitHit[k] { hit = true }
            }
            let jitter = jCount > 0 ? jSum / Double(jCount) : 0
            let speed = sCount > 0 ? sSum / Double(sCount) : 0
            // 1 コマ(0.25 秒)あたり画面の 1.5% 未満の揺れは気にしない、6% で最大
            shake[b] = clamp01((jitter - 0.015) / 0.045)
            whip[b] = hit ? 1 : clamp01((speed - 0.06) / 0.10)
            if residualCount[b] > 0 {
                let residual = residualSum[b] / Double(residualCount[b])
                // 手ぶれ中は回転やゆがみも差に出るので割り引く
                motion[b] = residual * (1 - 0.5 * shake[b])
                motionMeasured[b] = true
            }
        }
        fillGaps(&motion, measured: motionMeasured)

        // --- ピント・明るさ ---
        var sharpness = [Double](repeating: -1, count: n)
        var exposure = [Double](repeating: 0, count: n)
        var metricMeasured = [Bool](repeating: false, count: n)
        for b in 0..<n where state.metricCount[b] > 0 {
            let c = Double(state.metricCount[b])
            sharpness[b] = state.sharpSum[b] / c
            exposure[b] = state.exposureSum[b] / c
            metricMeasured[b] = true
        }
        fillGaps(&sharpness, measured: metricMeasured)
        fillGaps(&exposure, measured: metricMeasured)
        var descriptors = state.descriptors
        var lastDescriptor: ShotDescriptor? = nil
        for b in 0..<n {
            if let d = descriptors[b] {
                lastDescriptor = d
            } else {
                descriptors[b] = lastDescriptor
            }
        }

        // 顔は 1 秒に 1 回、画のよさは 2 秒に 1 回しか見ないので、見ていないマスには直前の値を引き継ぐ
        var face = state.faceScore
        fillGaps(&face, measured: state.faceSampled)
        var visual = state.visual
        var visualKind = state.visualKind
        var subjects = state.subject
        var lastValue = 0.0
        var lastKind = VisualKind.none
        var lastSubject = 0.0
        for b in 0..<n {
            if state.visualSampled[b] {
                lastValue = visual[b]
                lastKind = visualKind[b]
                lastSubject = subjects[b]
            } else {
                visual[b] = lastValue
                visualKind[b] = lastKind
                subjects[b] = lastSubject
            }
        }
        return VideoFeatures(motion: motion, shake: shake, whip: whip, sharpness: sharpness,
                             exposure: exposure, face: face, visual: visual, visualKind: visualKind,
                             subject: subjects, descriptors: descriptors, prints: state.prints)
    }

    /// 暗すぎ・白とびの減点 0...1(夜景などもあるので強くはしない)
    private static func exposurePenalty(_ m: ShotFrameMetrics) -> Double {
        let under = max(clamp01((50 - m.meanLuma) / 35), clamp01((m.darkFraction - 0.45) / 0.4))
        let over = max(clamp01((m.meanLuma - 210) / 35), clamp01((m.brightFraction - 0.25) / 0.4))
        return max(under, over)
    }

    /// 測れなかったマスを直前の値で埋める(先頭は最初に測れた値で埋める)
    private static func fillGaps(_ values: inout [Double], measured: [Bool]) {
        guard values.count == measured.count else { return }
        var last: Double? = nil
        for i in 0..<values.count {
            if measured[i] {
                last = values[i]
            } else if let last {
                values[i] = last
            }
        }
        guard let first = measured.firstIndex(of: true) else { return }
        for i in 0..<first { values[i] = values[first] }
    }

    /// 1 コマの「映したいものが映っているか」を 0...1 にする。
    /// 美しさ(-1...1 → 0...1、記録用の画は 0)を土台に、景色・笑顔・カメラ目線を足す
    private static func judgeVisual(buffer: CVPixelBuffer, aesthetic: VNImageAestheticsScoresObservation?,
                                    labels: [VNClassificationObservation], hasFace: Bool,
                                    toCamera: Bool) -> (score: Double, kind: VisualKind) {
        var base = 0.0
        if let aesthetic {
            // 書類・画面写真のような「記録用」の画は美しさに数えない
            base = aesthetic.isUtility ? 0 : clamp01((Double(aesthetic.overallScore) + 1) / 2)
        }
        var score = base * 0.6
        var kind = VisualKind.none

        // 景色: 分類の上位に空・海・山・街並みなどがあれば加点
        var scenery = false
        for label in labels.prefix(8) where label.confidence > 0.3 {
            if PacingAnalyzer.sceneName(label.identifier) != nil {
                scenery = true
                break
            }
        }
        if scenery, !hasFace || base > 0.5 {
            score += 0.25
            kind = .scenery
        }

        // 表情: 顔があるコマだけ CIDetector で笑顔を見る(顔がなければ飛ばして負荷を抑える)
        var smiling = false
        if hasFace, let detector = PacingAnalyzer.faceDetector {
            let image = CIImage(cvPixelBuffer: buffer)
            if let features = detector.features(in: image, options: [CIDetectorSmile: true]) as? [CIFaceFeature],
               features.contains(where: { $0.hasSmile }) {
                smiling = true
            }
        }
        if smiling {
            score += 0.3
            kind = .expression
        }

        // カメラ目線: 大きな顔が正面を向いている(笑顔と重なれば両方足す)
        if toCamera {
            score += 0.3
            kind = .toCamera
        }
        return (clamp01(score), kind)
    }

    // MARK: - 区間の選択

    private static func weights(for settings: AutoEditSettings) -> Weights {
        var w: Weights
        // 画のよさ(景色・表情・カメラ目線)は、Vlog・家族の記録では会話と同じかそれ以上に、
        // 解説・ドキュメンタリーでは会話より低めに効かせる
        switch settings.style {
        case .documentary: w = Weights(loud: 0.15, speech: 0.4, motion: 0.15, face: 0.2, visual: 0.3)
        case .vlog: w = Weights(loud: 0.15, speech: 0.25, motion: 0.25, face: 0.2, visual: 0.35)
        case .short: w = Weights(loud: 0.25, speech: 0.15, motion: 0.35, face: 0.15, visual: 0.3)
        case .family: w = Weights(loud: 0.15, speech: 0.3, motion: 0.2, face: 0.3, visual: 0.3)
        case .howto: w = Weights(loud: 0.15, speech: 0.5, motion: 0.15, face: 0.2, visual: 0.15)
        }
        if !settings.preferFaces { w.face *= 0.3 }
        if !settings.preferSpeech { w.speech *= 0.3 }
        // 作り方で決めたもの(料理・動物・景色)が映っている場面を、ほかの理由より先に選ぶ
        if settings.planHints?.subject != nil { w.subject = 0.6 }
        let sum = w.loud + w.speech + w.motion + w.face + w.visual + w.subject
        if sum > 0 {
            w.loud /= sum
            w.speech /= sum
            w.motion /= sum
            w.face /= sum
            w.visual /= sum
            w.subject /= sum
        }
        return w
    }

    /// スタイルごとの区間の目安の長さ(秒)
    static func targetSegmentLength(for style: AutoEditStyle) -> Double {
        switch style {
        case .documentary: return 5
        case .vlog: return 3.5
        case .short: return 2.5
        case .family: return 4
        case .howto: return 5
        }
    }

    /// マスごとの点数 = 重み付き合計 × 画の質。音量と動きは作品全体の基準 7 割・クリップ内の基準 3 割で正規化する
    /// (クリップ内の分を少し残すのは、どのクリップもそのクリップのいちばんの所を出せるように)
    private static func binScores(clip: Clip, features f: ClipFeatures, weights w: Weights,
                                  norm: ProjectNorm) -> BinScores {
        let n = f.bins
        let clipLoud = max(0.003, ShotQuality.percentile(f.loudRaw, 0.95, fallback: 0.003))
        let clipMotion = max(1.0, ShotQuality.percentile(f.motionRaw, 0.9, fallback: 1.0))
        // ピント: そのクリップのふだんよりがくっと落ちた所(動きぶれ・ピント合わせ中)と、
        // そもそもぼけている所を減点する。測れなかったマス(-1)は数えない
        let measuredSharpness = f.sharpness.filter { $0 >= 0 }
        let clipSharp = ShotQuality.percentile(measuredSharpness, 0.5, fallback: -1)
        let perSecond = Double(binsPerSecond)
        let sourceDuration = clip.duration

        var score = [Double](repeating: 0, count: n)
        var dominant = [Int](repeating: 0, count: n)
        var motion = [Double](repeating: 0, count: n)
        for b in 0..<n {
            let loud = f.hasAudio
                ? 0.7 * min(1, f.loudRaw[b] / norm.loudP95) + 0.3 * min(1, f.loudRaw[b] / clipLoud)
                : 0
            let m = f.hasVideo
                ? 0.7 * min(1, f.motionRaw[b] / norm.motionP90) + 0.3 * min(1, f.motionRaw[b] / clipMotion)
                : 0
            motion[b] = clamp01(m)
            let parts: [Double] = [w.loud * clamp01(loud), w.speech * f.speech[b],
                                   w.motion * motion[b], w.face * f.face[b],
                                   w.visual * f.visual[b], w.subject * f.subject[b]]
            let total = parts.reduce(0, +)
            dominant[b] = leadingReason(parts, isLoud: f.hasAudio && f.loudRaw[b] >= norm.loudPeak)

            // 画の質
            var blur = 0.0
            let sharp = f.sharpness[b]
            if sharp >= 0 && clipSharp > 0 {
                let dip = clamp01(1 - sharp / (0.55 * clipSharp))
                let soft = clamp01((40 - sharp) / 30)
                blur = max(0.8 * dip, soft)
            }
            // 素材の最初と最後(カメラを構える・下ろす所)。トリミングで切った端は弱めに見る
            let t = clip.startTime + (Double(b) + 0.5) / perSecond
            var edge = 0.0
            edge = max(edge, clamp01(1 - t / edgeSeconds))
            if sourceDuration.isFinite && sourceDuration > 0 {
                edge = max(edge, clamp01(1 - (sourceDuration - t) / edgeSeconds))
            }
            let trimEdge = max(clamp01(1 - (t - clip.startTime) / edgeSeconds),
                               clamp01(1 - (clip.endTime - t) / edgeSeconds))
            edge = max(edge, 0.3 * trimEdge)
            // 話し始めているなら構え始めでも残す(文の頭は SpeechGuard が守る)
            edge *= 1 - 0.5 * clamp01(f.speech[b])

            let quality = (1 - 0.5 * clamp01(f.shake[b]))
                * (1 - 0.35 * blur)
                * (1 - 0.3 * clamp01(f.exposure[b]))
                * (1 - 0.3 * clamp01(f.whip[b]))
                * (1 - 0.6 * edge)
            score[b] = total * quality
        }
        return BinScores(score: score, dominant: dominant, motion: motion)
    }

    /// 目立つものが無い(どの点もほとんど 0)
    static let noReason = 6

    /// 点数(0 音量 / 1 会話 / 2 動き / 3 顔 / 4 画 / 5 優先して選ぶもの)の中でいちばん効いたもの。
    /// 音量は、はっきり大きい音のときだけ理由にする(前は、音の無い動画でも先頭の「音が盛り上がる場面」が付いていた)
    static func leadingReason(_ parts: [Double], isLoud: Bool) -> Int {
        var best = noReason
        var value = 0.02
        for (i, part) in parts.enumerated() where part > value && (i != 0 || isLoud) {
            best = i
            value = part
        }
        return best
    }

    private static func segments(for clip: Clip, clipIndex: Int, features f: ClipFeatures, scores: BinScores,
                                 settings: AutoEditSettings, norm: ProjectNorm) -> [Candidate] {
        let n = f.bins
        guard n > 0, scores.score.count == n else { return [] }
        let score = scores.score
        let perSecond = Double(binsPerSecond)
        let duration = clip.trimmedDuration
        let target = targetSegmentLength(for: settings.style)
        // 窓の長さは目安の 0.7〜1.4 倍(1.5〜7 秒)、0.25 秒刻み
        let minBins = max(6, Int((max(1.5, target * 0.7) * perSecond).rounded()))
        let maxBins = max(minBins, Int((min(7, target * 1.4) * perSecond).rounded()))
        let targetBins = Double(max(minBins, min(maxBins, Int((target * perSecond).rounded()))))

        var prefix = [Double](repeating: 0, count: n + 1)
        for b in 0..<n { prefix[b + 1] = prefix[b] + score[b] }
        func meanScore(_ s: Int, _ e: Int) -> Double {
            guard e > s else { return 0 }
            return (prefix[e] - prefix[s]) / Double(e - s)
        }
        func speechMean(_ s: Int, _ e: Int) -> Double {
            guard e > s else { return 0 }
            var sum = 0.0
            for b in s..<e { sum += f.speech[b] }
            return sum / Double(e - s)
        }
        func makeCandidate(_ s: Int, _ e: Int) -> Candidate? {
            let startTime = clip.startTime + Double(s) / perSecond
            let endTime = min(clip.endTime, clip.startTime + Double(e) / perSecond)
            guard endTime - startTime >= 1 else { return nil }
            let dom = majority(Array(scores.dominant[s..<e]))
            let kind = majorityKind(Array(f.visualKind[s..<e]))
            let reason = f.hasVideo || f.hasAudio
                ? reasonText(dominant: dom, visualKind: kind, subject: settings.planHints?.subject)
                : String(localized: "中身を調べられなかった場面")
            let segment = HighlightSegment(clipID: clip.id, start: startTime, end: endTime,
                                           score: clamp01(meanScore(s, e)), reason: reason)
            // 似た画の見分けには窓の真ん中に近いコマを使う
            let middle = (s + e) / 2
            var descriptor: ShotDescriptor? = nil
            if middle < f.descriptors.count { descriptor = f.descriptors[middle] }
            var nearest: VNFeaturePrintObservation? = nil
            var nearestGap = Int.max
            for entry in f.prints where entry.bin >= s && entry.bin < e {
                let gap = abs(entry.bin - middle)
                if gap < nearestGap {
                    nearestGap = gap
                    nearest = entry.print
                }
            }
            return Candidate(clipIndex: clipIndex, segment: segment, speech: speechMean(s, e),
                             descriptor: descriptor, print: nearest)
        }

        // 短いクリップは丸ごと 1 件
        if duration <= Double(minBins) / perSecond + 0.5 || n <= minBins {
            return makeCandidate(0, n).map { [$0] } ?? []
        }

        let calmBonus = 0.04
        let midSpeechPenalty = 0.04
        let logRange = log(1.4)
        /// 窓の良さ: 平均点 × 長さの目安からの離れ具合 + 切れ目の良さ
        /// (動きの少ない所で始まり・終わる窓、話の途中で始まらない・終わらない窓を少し優先)
        func windowValue(_ s: Int, _ length: Int) -> Double {
            let e = s + length
            let lengthFactor = 1 - 0.12 * min(1, abs(log(Double(length) / targetBins)) / logRange)
            let calm = 1 - 0.5 * (scores.motion[s] + scores.motion[e - 1])
            var cut = calmBonus * calm
            if s > 0, f.speech[s] > 0.5, f.speech[s - 1] > 0.5 { cut -= midSpeechPenalty }
            if e < n, f.speech[e - 1] > 0.5, f.speech[e] > 0.5 { cut -= midSpeechPenalty }
            return meanScore(s, e) * lengthFactor + cut
        }

        var used = [Bool](repeating: false, count: n)
        var picked: [(start: Int, end: Int)] = []
        let maxCount = min(12, max(2, Int(duration / (target * 2.0))))
        let maxTotalBins = max(Int(6 * perSecond), maxBins)
        var firstScore = 0.0

        while picked.count < maxCount {
            var usedPrefix = [Int](repeating: 0, count: n + 1)
            for b in 0..<n { usedPrefix[b + 1] = usedPrefix[b] + (used[b] ? 1 : 0) }
            var bestStart = -1
            var bestLength = 0
            var bestValue = -Double.greatestFiniteMagnitude
            for length in minBins...maxBins where length <= n {
                for s in 0...(n - length) where usedPrefix[s + length] == usedPrefix[s] {
                    let v = windowValue(s, length)
                    if v > bestValue {
                        bestValue = v
                        bestStart = s
                        bestLength = length
                    }
                }
            }
            guard bestStart >= 0 else { break }
            let plain = meanScore(bestStart, bestStart + bestLength)
            // 2 件目以降は、そのクリップのいちばんの 45% 以上、かつ作品全体で見て平凡以上のものだけ
            if !picked.isEmpty && (plain < firstScore * 0.45 || plain < norm.scoreFloor) { break }
            if picked.isEmpty { firstScore = plain }

            var s = bestStart
            var e = bestStart + bestLength   // [s, e)
            // 会話の途中で切らない: 終わりを最大 2 秒延ばし、始まりを最大 1 秒戻す
            var extended = 0
            while e < n, !used[e], f.speech[e] > 0.5, extended < 2 * binsPerSecond, e - s < maxTotalBins {
                e += 1
                extended += 1
            }
            var back = 0
            while s > 0, !used[s - 1], f.speech[s - 1] > 0.5, back < binsPerSecond, e - s < maxTotalBins {
                s -= 1
                back += 1
            }
            for b in s..<e { used[b] = true }
            picked.append((start: s, end: e))
        }

        var result: [Candidate] = []
        for p in picked {
            if let candidate = makeCandidate(p.start, p.end) { result.append(candidate) }
        }
        return result
    }

    // MARK: - 似た画の取り除き

    /// 作品全体で、すでに選んだ候補と似た画の候補を外す(点数の高い順に見る)。
    /// 話している候補どうしは画が似ていても内容が違うので外さない。
    /// 外しすぎて目標の長さに足りなくなるときは、外した中から点数を下げて戻す
    private static func removeDuplicates(_ candidates: [Candidate], target: Double) -> [Candidate] {
        guard candidates.count > 1 else { return candidates }
        let ordered = candidates.sorted { $0.segment.score > $1.segment.score }

        // VNFeaturePrint の距離は版によって大きさが違うので、候補どうしの距離の中央値に対する割合で判定する
        var printThreshold: Double? = nil
        let withPrints = ordered.compactMap { $0.print }.prefix(60)
        if withPrints.count >= 4 {
            var distances: [Double] = []
            let list = Array(withPrints)
            for i in 0..<list.count {
                for j in (i + 1)..<list.count {
                    if let d = printDistance(list[i], list[j]) { distances.append(d) }
                }
            }
            if distances.count >= 6 {
                let median = ShotQuality.percentile(distances, 0.5, fallback: 0)
                if median > 0 { printThreshold = median * 0.4 }
            }
        }

        func isDuplicate(_ a: Candidate, _ b: Candidate) -> Bool {
            if a.speech > 0.4 && b.speech > 0.4 { return false }
            if let threshold = printThreshold, let pa = a.print, let pb = b.print,
               let d = printDistance(pa, pb) {
                return d < threshold
            }
            if let da = a.descriptor, let db = b.descriptor {
                let similarity = ShotQuality.similarity(da, db)
                return similarity.color > 0.88 && similarity.layout > 0.9
            }
            return false
        }

        var kept: [Candidate] = []
        var dropped: [Candidate] = []
        for candidate in ordered {
            if kept.contains(where: { isDuplicate(candidate, $0) }) {
                dropped.append(candidate)
            } else {
                kept.append(candidate)
            }
        }

        if target > 0 && !dropped.isEmpty {
            var keptDuration = 0.0
            for c in kept { keptDuration += c.segment.end - c.segment.start }
            for var c in dropped {
                if keptDuration >= target * 1.2 { break }
                c.segment.score = clamp01(c.segment.score * 0.4)
                keptDuration += c.segment.end - c.segment.start
                kept.append(c)
            }
        }
        return kept
    }

    private static func printDistance(_ a: VNFeaturePrintObservation, _ b: VNFeaturePrintObservation) -> Double? {
        var distance: Float = 0
        do {
            try a.computeDistance(&distance, to: b)
        } catch {
            return nil
        }
        return distance.isFinite ? Double(distance) : nil
    }

    private static func clamp01(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(1, max(0, value))
    }

    /// 窓の中でいちばん多かった理由。どれも窓の 4 分の 1 に満たなければ「目立つものなし」
    static func majority(_ values: [Int]) -> Int {
        var counts = [Int](repeating: 0, count: noReason)
        for v in values where v >= 0 && v < noReason { counts[v] += 1 }
        var best = 0
        for i in 1..<noReason where counts[i] > counts[best] { best = i }
        return counts[best] > 0 && counts[best] * 4 >= values.count ? best : noReason
    }

    /// 窓の中でいちばん多かった画の種類(.none 以外があればそちらを優先)
    private static func majorityKind(_ values: [VisualKind]) -> VisualKind {
        var counts = [Int](repeating: 0, count: 4)
        for v in values { counts[v.rawValue] += 1 }
        var best = 0
        for i in 1..<4 where counts[i] > 0 && (best == 0 || counts[i] > counts[best]) { best = i }
        return VisualKind(rawValue: best) ?? .none
    }

    private static func reasonText(dominant: Int, visualKind: VisualKind, subject: AutoEditSubject?) -> String {
        switch dominant {
        case 5:
            switch subject ?? .scenery {
            case .food: return String(localized: "料理が映っている場面")
            case .animal: return String(localized: "動物が映っている場面")
            case .scenery: return String(localized: "景色がきれい")
            }
        case noReason: return String(localized: "音や動きが少なめの場面")
        case 1:
            // 話していて、かつカメラ目線ならそちらを理由にする
            if visualKind == .toCamera { return String(localized: "カメラ目線で話している") }
            return String(localized: "話している場面")
        case 2: return String(localized: "動きのある場面")
        case 3:
            switch visualKind {
            case .expression: return String(localized: "表情がいい")
            case .toCamera: return String(localized: "カメラ目線で話している")
            case .scenery, .none: return String(localized: "顔が映っている場面")
            }
        case 4:
            switch visualKind {
            case .scenery: return String(localized: "景色がきれい")
            case .expression: return String(localized: "表情がいい")
            case .toCamera: return String(localized: "カメラ目線で話している")
            case .none: return String(localized: "画がきれい")
            }
        default: return String(localized: "音が盛り上がる場面")
        }
    }
}

/// 音の分類(SoundAnalysis)の結果から、話し声らしい区間を集める。
/// 1 秒の窓ごとに「話し声・会話・ナレーション・ささやき・叫び」などのいちばん高い確からしさを見る
final class SpeechClassObserver: NSObject, SNResultsObserving {
    private let lock = NSLock()
    private var ranges: [(start: Double, end: Double)] = []
    /// はっきり話し声と分かった窓
    private var talking: [(start: Double, end: Double)] = []
    /// この確からしさ以上なら話し声とみなす(BGM や雑音と重なった声も拾えるよう低め)
    private static let threshold = 0.25
    /// この確からしさ以上なら、はっきり話し声とみる
    private static let talkingThreshold = 0.5

    /// 話し声そのもの(笑い声・叫び声・歌・ざわめきは入れない)
    private static func isTalkingLabel(_ identifier: String) -> Bool {
        let id = identifier.lowercased()
        return id.contains("speech") || id.contains("conversation") || id.contains("narration") || id.contains("whisper")
    }

    private static func isSpeechLabel(_ identifier: String) -> Bool {
        let id = identifier.lowercased()
        return id.contains("speech") || id.contains("speak") || id.contains("conversation")
            || id.contains("narration") || id.contains("whisper") || id.contains("shout")
            || id.contains("yell") || id.contains("babbl")
            // 笑い声・歌も「声」として残す(切ると笑っている所が消える)
            || id.contains("laugh") || id.contains("giggl") || id.contains("chuckl") || id.contains("sing")
    }

    func request(_ request: SNRequest, didProduce result: SNResult) {
        guard let result = result as? SNClassificationResult else { return }
        var best = 0.0
        var spoken = 0.0
        var sung = 0.0
        for c in result.classifications where Self.isSpeechLabel(c.identifier) {
            best = max(best, c.confidence)
            if Self.isTalkingLabel(c.identifier) { spoken = max(spoken, c.confidence) }
            if c.identifier.lowercased().contains("sing") { sung = max(sung, c.confidence) }
        }
        guard best >= Self.threshold else { return }
        let start = result.timeRange.start.seconds
        let end = (result.timeRange.start + result.timeRange.duration).seconds
        guard start.isFinite, end.isFinite, end > start else { return }
        lock.lock()
        ranges.append((start, end))
        if spoken >= Self.talkingThreshold, spoken > sung { talking.append((start, end)) }
        lock.unlock()
    }

    func request(_ request: SNRequest, didFailWithError error: Error) {}

    func requestDidComplete(_ request: SNRequest) {}

    /// 話し声の区間(offset を足した秒。重なる窓はつなぐ)
    func speechRanges(offset: Double) -> [ClosedRange<Double>] {
        lock.lock()
        let found = ranges
        lock.unlock()
        return Self.joined(found, offset: offset)
    }

    /// はっきり話し声と分かった区間(同じ形)
    func talkingRanges(offset: Double) -> [ClosedRange<Double>] {
        lock.lock()
        let found = talking
        lock.unlock()
        return Self.joined(found, offset: offset)
    }

    private static func joined(_ found: [(start: Double, end: Double)], offset: Double) -> [ClosedRange<Double>] {
        let sorted = found.sorted { $0.start < $1.start }
        var merged: [ClosedRange<Double>] = []
        for r in sorted {
            let a = r.start + offset
            let b = r.end + offset
            if let last = merged.last, a <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound...max(last.upperBound, b)
            } else {
                merged.append(a...b)
            }
        }
        return merged
    }
}
