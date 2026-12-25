import Foundation
import AVFoundation
@testable import VideoEditor

// =====================================================================
// おまかせ編集の検査からアプリのコードを呼ぶのは、このファイルだけ。
// AutoEditor / HighlightAnalyzer / TalkCleanup / AutoEditSettings の形が変わったら、ここだけ直せばよい。
//
// 流れは AutoEditViews.swift の AutoEditSheetView.build() と同じ:
//   1. 目標が 0 より大きければ HighlightAnalyzer.analyze で見どころを探す(build の中で探すのと同じ。数を表に出すため先に呼ぶ)
//   2. AutoEditor.build
//   3. TalkCleanup.plan(minimumSpeechShare = 0.35)。目標があり、4 分の 1 を超えて縮むなら
//      「話していない所」「調べ物」をやめ、それでも超えるなら整理しない
//   4. EditorProject に restore して TalkCleanup.apply、できあがりの長さは CompositionBuilder.totalDuration
// 書き出しは ExportPipeline(アプリの書き出しと同じ AVAssetReader → AVAssetWriter)を 720p・15 fps で直接使う。
// =====================================================================

/// 素材を読み込んだプロジェクト
struct AutoEditInput {
    let snapshot: ProjectSnapshot
    /// 素材の合計の長さ(秒)
    let footageSeconds: Double
    let clipCount: Int
    let hasBGM: Bool
}

/// おまかせ編集 1 回分の結果
struct AutoEditOutcome {
    fileprivate let finalSnapshot: ProjectSnapshot
    /// 頼んだスタイル(AutoEditStyle の rawValue)
    let style: String
    let highlightCount: Int
    /// AutoEditor.build の直後の長さ(秒、トランジションの重なりを引いた後)
    let builtSeconds: Double
    /// 話の整理のあとの長さ(秒)
    let finalSeconds: Double
    /// 話の整理が最初に出した、詰める秒の合計(4 分の 1 の歯止めをかける前)
    let cleanupPlannedSeconds: Double
    /// できあがりの各カットの長さ(秒)
    let pieceSeconds: [Double]
    /// 使った素材の数(同じファイルは 1 つ)
    let distinctClips: Int
    let hasBGM: Bool
    /// 何に時間がかかったか(秒)
    let analyzeSeconds: Double
    let buildSeconds: Double
    let cleanupSeconds: Double

    /// おまかせ編集の直後(話の整理の前)の切れ目の検査
    /// 同じ素材で、すぐ続き(1.5 秒未満あけて)のカットが並んだ数(少しだけ飛ぶジャンプカット)
    let jumpCuts: Int
    /// 1 秒未満のカットの数(最後のカット・写真を除く)
    let shortPieces: Int
    /// カメラを振っている途中・揺れている所(向かなさ 0.9 以上)で切った数(参考)
    let roughCuts: Int

    /// 話のクリップとして、音のない間だけを切った切れ端の数(AutoEditor.isTalkPlanned)
    let talkPieces: Int
    /// そのうち、端が声かもしれない音の途中にある数(0 でなければ、言葉の途中で切っている)
    let talkEdgesInSound: Int
    /// 話のクリップとして切っていない切れ端で、端が声かもしれない音の途中にある数(参考。最後の確認で外へ出すが、
    /// 長さの上限・隣の切れ端との間が足りないときは残る)
    let otherEdgesInSound: Int
    /// できあがりのカットのうち、声かもしれない音が 3 割未満のカットのいちばん長いもの(秒)
    let longestQuietPiece: Double
    /// 声かもしれない音が 3 割以上のカットのいちばん長いもの(秒)。話の切れ目まで延びるので、長くてよい
    let longestSpeechPiece: Double
    /// 素材ごとの音の様子(声かもしれない音・声と確かめられた音の秒)
    let voiceNote: String
    /// おまかせ編集の直後の切れ端の並び(T = 話のクリップとして切った切れ端)
    let pieceNote: String

    var cleanupAppliedSeconds: Double { max(0, builtSeconds - finalSeconds) }
    var longestPiece: Double { pieceSeconds.max() ?? 0 }
}

enum AutoEditHarness {

    /// 動画ファイルからプロジェクトを作る(取り込みと同じ MediaStore.makeClip)
    static func loadInput(urls: [URL], bgmURL: URL?) async throws -> AutoEditInput {
        var clips: [Clip] = []
        for url in urls {
            let clip = try await MediaStore.makeClip(from: url)
            clips.append(clip)
        }
        let project = EditorProject()
        project.clips = clips
        if let bgmURL {
            project.audio.bgmURL = bgmURL
            project.audio.bgmName = bgmURL.deletingPathExtension().lastPathComponent
            project.audio.bgmSourceStart = 0
        }
        let snapshot = project.snapshot()
        return AutoEditInput(snapshot: snapshot,
                             footageSeconds: CompositionBuilder.totalDuration(for: snapshot),
                             clipCount: clips.count,
                             hasBGM: bgmURL != nil)
    }

    /// style: AutoEditStyle の rawValue("short" / "vlog" / "documentary" / "family" / "howto")
    static func run(_ input: AutoEditInput, style: String, targetSeconds: Double, useBeats: Bool) async throws -> AutoEditOutcome {
        var settings = AutoEditSettings()
        settings.style = AutoEditStyle(rawValue: style) ?? .documentary
        settings.targetDuration = targetSeconds
        settings.useBGMBeats = useBeats && input.hasBGM
        let snapshot = input.snapshot

        // 1. 見どころ(目標 0 = 全部使う ときは、画面と同じく探さない)
        var clock = Date()
        var highlights: [HighlightSegment]? = nil
        if settings.targetDuration > 0 {
            highlights = try await HighlightAnalyzer.analyze(snapshot: snapshot, settings: settings, progress: nil)
        }
        let analyzeSeconds = Date().timeIntervalSince(clock)

        // 2. おまかせ編集
        clock = Date()
        let built = try await AutoEditor.build(snapshot: snapshot, settings: settings, highlights: highlights, progress: nil)
        let buildSeconds = Date().timeIntervalSince(clock)
        let builtSeconds = CompositionBuilder.totalDuration(for: built)
        var jumpCuts = 0
        var shortPieces = 0
        var roughCuts = 0
        var talkPieces = 0
        var talkEdgesInSound = 0
        var otherEdgesInSound = 0
        // 編集後のクリップは新しい ID なので、映像の解析結果は元のクリップ(同じファイル)の ID で引く
        let sourceID = Dictionary(snapshot.clips.map { ($0.url, $0.id) }, uniquingKeysWith: { a, _ in a })
        let sourceClip = Dictionary(snapshot.clips.map { ($0.url, $0) }, uniquingKeysWith: { a, _ in a })
        let sourceName = Dictionary(snapshot.clips.enumerated().map { ($0.element.url, "c\($0.offset + 1)") },
                                    uniquingKeysWith: { a, _ in a })
        var pieceWords: [String] = []
        for (i, clip) in built.clips.enumerated() {
            if i + 1 < built.clips.count, !clip.isStill, clip.outputDuration < 0.95 { shortPieces += 1 }
            // 話のクリップとして切った切れ端: 端が声かもしれない音の途中に無いこと(素材そのものの端は除く)
            let planned = AutoEditor.isTalkPlanned(clip)
            if planned { talkPieces += 1 }
            if !clip.isStill {
                // おまかせ編集が守る区間と同じもの(45 秒より長く鳴り続ける音は、話ではないので入らない)
                let runs = HighlightAnalyzer.protectedRuns(for: sourceID[clip.url] ?? clip.id)
                let source = sourceClip[clip.url]
                for (edge, isStart) in [(clip.startTime, true), (clip.endTime, false)] {
                    if let source, abs(edge - (isStart ? source.startTime : source.endTime)) < 0.02 { continue }
                    if runs.contains(where: { edge > $0.lowerBound + 0.02 && edge < $0.upperBound - 0.02 }) {
                        if planned {
                            talkEdgesInSound += 1
                        } else {
                            otherEdgesInSound += 1
                        }
                    }
                }
            }
            pieceWords.append(String(format: "%@ %.1f-%.1f%@", sourceName[clip.url] ?? "?", clip.startTime, clip.endTime,
                                     planned ? " T" : ""))
            if i > 0 {
                let previous = built.clips[i - 1]
                // 話のクリップで間を詰めた所は、少しだけ飛ぶのが普通(話の動画の切り方)。数えない
                let talkJoin = planned && AutoEditor.isTalkPlanned(previous)
                if previous.url == clip.url, !clip.isStill, !talkJoin, clip.startTime >= previous.endTime - 0.01,
                   (clip.startTime - previous.endTime) / max(clip.speed, 0.01) < 1.5 {
                    jumpCuts += 1
                }
                if let a = HighlightAnalyzer.cutCost(clipID: sourceID[previous.url] ?? previous.id, at: previous.endTime - 0.05), a >= 0.9 { roughCuts += 1 }
                if let b = HighlightAnalyzer.cutCost(clipID: sourceID[clip.url] ?? clip.id, at: clip.startTime + 0.05), b >= 0.9 { roughCuts += 1 }
            }
        }

        // 3. 話の整理(AutoEditSheetView.build と同じ条件)
        clock = Date()
        var cleanup = TalkCleanupOptions(settings: settings)
        cleanup.minimumSpeechShare = 0.35
        var plan = TalkCleanupPlan()
        var plannedSeconds = 0.0
        if cleanup.isEnabled {
            do {
                plan = try await TalkCleanup.plan(snapshot: built, subtitles: built.subtitles, options: cleanup)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                plan = TalkCleanupPlan()
            }
            plannedSeconds = plan.totalSeconds
            let layoutEnd = CompositionBuilder.timelineLayout(for: built).last?.end ?? 0
            if layoutEnd > 0, settings.targetDuration > 0 {
                let limit = layoutEnd * 0.25
                if plan.totalSeconds > limit {
                    plan.cuts.removeAll { $0.reason == .nonSpeech || $0.reason == .lookup }
                }
                if plan.totalSeconds > limit {
                    plan = TalkCleanupPlan()
                }
            }
        }
        let finalSnapshot = await applyCleanup(plan, to: built)
        let cleanupSeconds = Date().timeIntervalSince(clock)

        // できあがりのカットを、話しているカット(声かもしれない音が 3 割以上)とそれ以外に分けて、いちばん長いものを見る
        var longestQuiet = 0.0
        var longestSpeech = 0.0
        for clip in finalSnapshot.clips {
            var covered = 0.0
            for run in HighlightAnalyzer.protectedRuns(for: sourceID[clip.url] ?? clip.id) {
                covered += max(0, min(run.upperBound, clip.endTime) - max(run.lowerBound, clip.startTime))
            }
            if covered >= 0.3 * max(clip.trimmedDuration, 0.01) {
                longestSpeech = max(longestSpeech, clip.outputDuration)
            } else {
                longestQuiet = max(longestQuiet, clip.outputDuration)
            }
        }
        var voiceWords: [String] = []
        for (i, clip) in snapshot.clips.enumerated() {
            let sound = HighlightAnalyzer.soundRuns(for: clip.id).reduce(0.0) { $0 + ($1.upperBound - $1.lowerBound) }
            let sure = HighlightAnalyzer.voiceRuns(for: clip.id).reduce(0.0) { $0 + ($1.upperBound - $1.lowerBound) }
            voiceWords.append(String(format: "c%d %.0fs: sound %.1f, confirmed %.1f%@", i + 1, clip.trimmedDuration, sound, sure,
                                     HighlightAnalyzer.hasLikelySpeech(for: clip.id) ? " (speech)" : ""))
        }

        return AutoEditOutcome(finalSnapshot: finalSnapshot,
                               style: settings.style.rawValue,
                               highlightCount: highlights?.count ?? 0,
                               builtSeconds: builtSeconds,
                               finalSeconds: CompositionBuilder.totalDuration(for: finalSnapshot),
                               cleanupPlannedSeconds: plannedSeconds,
                               pieceSeconds: finalSnapshot.clips.map { $0.outputDuration },
                               distinctClips: Set(finalSnapshot.clips.map { $0.url }).count,
                               hasBGM: finalSnapshot.audio.bgmURL != nil,
                               analyzeSeconds: analyzeSeconds,
                               buildSeconds: buildSeconds,
                               cleanupSeconds: cleanupSeconds,
                               jumpCuts: jumpCuts,
                               shortPieces: shortPieces,
                               roughCuts: roughCuts,
                               talkPieces: talkPieces,
                               talkEdgesInSound: talkEdgesInSound,
                               otherEdgesInSound: otherEdgesInSound,
                               longestQuietPiece: longestQuiet,
                               longestSpeechPiece: longestSpeech,
                               voiceNote: voiceWords.joined(separator: "; "),
                               pieceNote: pieceWords.joined(separator: " | "))
    }

    /// 画面と同じく EditorProject に入れて詰める(TalkCleanup.apply は MainActor)
    @MainActor
    private static func applyCleanup(_ plan: TalkCleanupPlan, to built: ProjectSnapshot) -> ProjectSnapshot {
        let project = EditorProject()
        project.restore(built)
        if !plan.isEmpty {
            TalkCleanup.apply(plan, to: project)
        }
        return project.snapshot()
    }

    /// できあがりを .mp4 に書き出す(720p・15 fps・H.264。見て確かめる用なので軽くする)。
    /// 戻り値: 気になったこと(読めなかった素材など)。無ければ nil
    static func export(_ outcome: AutoEditOutcome, to url: URL) async throws -> String? {
        var snapshot = outcome.finalSnapshot
        snapshot.canvas.resolution = .hd720
        snapshot.canvas.frameRate = 15
        snapshot.canvas.codec = .h264
        snapshot.canvas.preserveHDR = false
        let built = try await CompositionBuilder.build(snapshot, purpose: .export)
        try? FileManager.default.removeItem(at: url)
        let pipeline = ExportPipeline(built: built,
                                      outputURL: url,
                                      videoBitrate: 1_500_000,
                                      preferHEVC: false,
                                      frameRate: 15,
                                      fileType: .mp4,
                                      onProgress: { _ in })
        switch await pipeline.run() {
        case .completed:
            break
        case .cancelled:
            throw CancellationError()
        case .failed(let error):
            throw error
        }
        guard !built.unreadableMedia.isEmpty else { return nil }
        return "unreadable media: " + built.unreadableMedia.map { $0.name }.joined(separator: ", ")
    }
}
