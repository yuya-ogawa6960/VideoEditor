import Foundation
import AVFoundation
import CoreGraphics
import CoreVideo

// =====================================================================
// CompositionBuilder: ProjectSnapshot → AVComposition + AVVideoComposition + AVAudioMix
//
// トラック構成:
//   映像: メイン A/B(偶数クリップ → A、奇数 → B。トランジションで隣と重なれる)
//         + マルチカムのアングル A/B + オーバーレイ動画(重なる分だけ増やす小さなプール)
//   音声: クリップ音声 A/B(偶数クリップ → A、奇数 → B。J/L カット・トランジションのクロスフェード)
//         + オーバーレイ音声(volume > 0 のみ) + ナレーション + BGM
//
// タイムライン: timelineLayout(for:) がトランジションの重なりを反映した各クリップの出力上の位置を返す。
//   クリップ N のトランジションは N と N+1 を duration だけ重ね(各クリップの半分まで)、全体は短くなる。
// 速度カーブ: トリミング範囲を等速の区間に分けて scaleTimeRange(音声も同じ)。
// 静止画・読めないクリップ: 黒のダミー映像(Caches に 1 回だけ生成)をトラックに入れて長さを確保し、
//   コンポジタは画像(静止画)または黒を描く。
// 逆再生: reversedURL を素材として使う(範囲は duration − endTime ... duration − startTime)。
// 音声エフェクト: AudioEffectsRenderer.cachedProcessedURL(for:effects:) が返す処理済みファイルを使う
//   (無ければ書き出しは作るのを待ち、プレビューは裏で作ってから作り直す)。
// 第4弾: 各層にマスク / 自動リフレーム / 手ぶれ補正 / 画質補正 / 3D ズームの設定をプレーン値で渡す。
//   速度区間に素材上の開始秒(sourceStart)を持たせ、コンポジタが出力時刻 → 元素材上の秒を求める。
// =====================================================================

enum RenderPurpose { case preview, export }

struct BuiltComposition {
    let composition: AVComposition
    let videoComposition: AVVideoComposition
    let audioMix: AVAudioMix?
    let renderSize: CGSize
    let duration: CMTime
    /// マルチカメラのアングルの区間を合成に入れられなかった数(0 でなければメインの映像で代わりに映る)
    var angleInsertFailures: Int = 0
    /// 読めなかった素材(メインの動画・重ねた動画や写真・ナレーション / 効果音 / 追加の曲・BGM のファイル)。
    /// 黒い画面や音の抜けた動画を「書き出し完了」にしないよう、書き出しはこれが空でなければ始める前に止める(ExportManager)。
    /// プレビューでは使わない
    var unreadableMedia: [UnreadableMedia] = []
}

/// 合成に入れられなかった(読めなかった)素材 1 件
struct UnreadableMedia: Sendable {
    /// 画面に出す名前(クリップ・重ねた素材・ナレーション / 効果音 / 曲の名前)
    let name: String
    /// 音が鳴るはずだった素材か(音声だけの書き出しでは、これが true のものだけを数える)
    let affectsAudio: Bool
    /// 読めないのではなく、同時に重ねられる数を超えて入れられなかった
    var isOverLimit: Bool = false
    /// 読めないのではなく、音声効果(声の変化・スピーチを強調など)の処理ができなかった。
    /// 前は黙って元の声のまま書き出していた(声を変えて誰か分からないようにしている人の、元の声が出てしまう)
    var isEffectFailure: Bool = false
}

/// 出力タイムライン上のクリップの位置(トランジションの重なりを反映した後の秒)
struct ClipPlacement {
    let clipID: UUID
    let start: Double
    let end: Double
    var duration: Double { max(0, end - start) }
}

enum CompositionBuilderError: LocalizedError {
    case noClips
    case noVideo
    case cannotCreateTrack
    /// どのクリップの映像も読めなかった(文言は noVideo と同じ。書き出しは、読めなかった素材の名前を伝える)
    case unreadableMedia([UnreadableMedia])

    var errorDescription: String? {
        switch self {
        case .noClips: return String(localized: "クリップがありません")
        case .noVideo, .unreadableMedia: return String(localized: "再生できる映像トラックがありません")
        case .cannotCreateTrack: return String(localized: "合成トラックを作成できませんでした")
        }
    }
}

enum CompositionBuilder {

    /// 全ての CMTime はこの timescale で扱う
    static let timescale: CMTimeScale = 600

    /// オーバーレイ動画 / オーバーレイ音声 / ナレーションそれぞれのトラック数の上限
    static let overlayVideoTrackLimit = 6
    private static let overlayAudioTrackLimit = 6
    /// ナレーション・効果音・読み上げ・分けた音声は同じ瞬間に重なりやすいので多めにする
    /// (前は 4 本で、5 本目が丸ごと黙って鳴らなかった。音声トラックは軽く、使う分だけ作る)
    private static let narrationTrackLimit = 24

    /// プレビュー用の合成でも、音声効果の処理済みファイルや声の区間ができるのを待つ(音声だけの書き出し)
    @TaskLocal static var waitsForAudioMaterials: Bool = false

    /// クリップ音声の最大音量(originalVolume × gain × クリップ音量 の上限)
    static let maxClipVolume: Float = 4

    /// 速度カーブを等速区間に分ける数
    private static let speedCurveSegmentCount = 24

    /// 等速のクリップで、音を鳴らすいちばん速い速度(これより速いと音は入れない。速度のパネルの上限は 100x)
    static let maxAudibleSpeed: Double = 10

    /// このクリップの音を鳴らせる速さか(タイムリマップは 10x までなので常に鳴らす)
    static func clipAudioAudible(_ clip: Clip) -> Bool {
        clip.speedCurve.enabled || clip.speed <= maxAudibleSpeed + 0.001
    }

    // MARK: - renderSize

    /// Output pixel size (even integers). export: short side = canvas.resolution.maxShortSide;
    /// preview: short side = min(that, 720). Aspect = canvas.aspect.ratio, or for .original the first clip's
    /// displaySize ratio (9:16 if there are no clips).
    /// クリップの形(幅 ÷ 高さ)。
    /// 「位置・クロップ」で 90° / 270° 回したクリップは縦横が入れ替わる(ClipFramingMath.sourceSize と同じ)。
    /// 前は横長の枠のまま、縦の映像が小さく黒帯付きで書き出されていた
    static func shape(of clip: Clip) -> CGFloat? {
        var size = clip.displaySize
        let turns = ((clip.geometry.rotationQuarterTurns % 4) + 4) % 4
        if turns % 2 == 1 { size = CGSize(width: size.height, height: size.width) }
        guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite else { return nil }
        return size.width / size.height
    }

    static func renderSize(for snapshot: ProjectSnapshot, purpose: RenderPurpose) -> CGSize {
        let maxShort = snapshot.canvas.resolution.maxShortSide
        let shortSide: CGFloat
        switch purpose {
        case .export: shortSide = maxShort
        case .preview: shortSide = min(maxShort, 720)
        }

        var ratio: CGFloat = 9.0 / 16.0
        if let r = snapshot.canvas.aspect.ratio {
            ratio = r
        } else if let shape = snapshot.clips.first.flatMap(Self.shape) {
            ratio = shape
        }
        if !ratio.isFinite || ratio <= 0 { ratio = 9.0 / 16.0 }

        let width: CGFloat
        let height: CGFloat
        if ratio >= 1 {
            height = shortSide
            width = shortSide * ratio
        } else {
            width = shortSide
            height = shortSide / ratio
        }
        return CGSize(width: compositionEven(width), height: compositionEven(height))
    }

    // MARK: - タイムラインの配置(トランジションの重なりを反映)

    /// クリップ N のトランジションで N と N+1 が重なる長さ(秒)。各クリップの出力長の半分まで
    static func transitionOverlap(from clip: Clip, to next: Clip) -> Double {
        guard clip.transition.isActive else { return 0 }
        let a = max(0, clip.outputDuration)
        let b = max(0, next.outputDuration)
        let d = min(clip.transition.duration, a / 2, b / 2)
        guard d.isFinite, d >= 0.05 else { return 0 }
        return d
    }

    /// 並べるときに前後のクリップが重なる長さ(秒)。話を消さないつなぎ方(keepsContent)は重ねないので 0
    static func layoutOverlap(from clip: Clip, to next: Clip) -> Double {
        clip.transition.keepsContent ? 0 : transitionOverlap(from: clip, to: next)
    }

    /// 話を消さないつなぎ方で、切り替わりの前後それぞれに足す映像の長さ(出力の秒。見た目の長さの半分)。前の方式なら 0
    static func contentHandle(from clip: Clip, to next: Clip) -> Double {
        guard clip.transition.keepsContent else { return 0 }
        let half = transitionOverlap(from: clip, to: next) / 2
        return half >= 0.025 ? half : 0
    }

    /// 各クリップの出力タイムライン上の開始・終了(重なり反映後)。clips と同じ順・同じ数
    static func timelineLayout(for snapshot: ProjectSnapshot) -> [ClipPlacement] {
        var result: [ClipPlacement] = []
        result.reserveCapacity(snapshot.clips.count)
        var t = 0.0
        let clips = snapshot.clips
        for (i, clip) in clips.enumerated() {
            let out = max(0, clip.outputDuration.isFinite ? clip.outputDuration : 0)
            let start = t
            let end = start + out
            result.append(ClipPlacement(clipID: clip.id, start: start, end: end))
            var next = end
            if i + 1 < clips.count {
                next = end - layoutOverlap(from: clip, to: clips[i + 1])
            }
            t = max(start, next)
        }
        return result
    }

    /// 作品全体の長さ(秒、重なり反映後)
    static func totalDuration(for snapshot: ProjectSnapshot) -> Double {
        timelineLayout(for: snapshot).last?.end ?? 0
    }

    /// オーバーレイのいちばん後ろの終わり(秒)
    static func overlayTailEnd(_ overlays: [OverlayClip]) -> Double {
        overlays.filter { $0.duration > 0.01 && $0.end.isFinite }.map(\.end).max() ?? 0
    }

    /// 声(ナレーション・読み上げ・吹き替えなど)のいちばん後ろの終わり(秒)。
    /// 効果音・追加の曲・映像から分けた音声・音量 0 のものは数えない(それらは今までどおり映像の終わりで切る)
    static func narrationTailEnd(_ narration: [NarrationClip], after mainEnd: Double = 0) -> Double {
        // mainEnd より前で終わるものは調べない(タイムラインの描画のたびに呼ばれるので軽くする)
        var tail = max(0, mainEnd)
        for clip in narration {
            guard clip.end > tail else { continue }
            guard clip.duration > 0.01, clip.end.isFinite, clip.track == nil, !clip.isMusic,
                  clip.soundRecipeID == nil, !SoundEffectLibrary.isGenerated(clip.url) else { continue }
            if clip.effectiveVolume.isFinite && clip.effectiveVolume <= 0.001 { continue }
            tail = max(tail, clip.end)
        }
        return tail
    }

    /// V1 の終わり(mainEnd)より後ろへはみ出してよいもの(オーバーレイ・声)のいちばん後ろの終わり(秒)。
    /// 前は声が映像の終わりで黙って切れていた。声のはみ出しがごく短い(0.15 秒まで)ときは伸ばさない
    /// (最後に黒いコマが一瞬だけ付くのを避ける)
    static func contentTailEnd(for snapshot: ProjectSnapshot, mainEnd: Double) -> Double {
        let overlayEnd = overlayTailEnd(snapshot.overlays)
        let voiceEnd = narrationTailEnd(snapshot.narration, after: mainEnd)
        return voiceEnd - mainEnd > 0.15 ? max(overlayEnd, voiceEnd) : overlayEnd
    }

    /// 再生・書き出しの長さ(秒)。V1 の終わりより後ろへはみ出したオーバーレイや声があれば、その終わりまで(後ろは黒)。
    /// 丸めの差だけのはみ出し(1 コマの半分まで)は数えない
    static func playbackDuration(for snapshot: ProjectSnapshot) -> Double {
        let main = totalDuration(for: snapshot)
        let tail = contentTailEnd(for: snapshot, mainEnd: main)
        let fps = Double(min(max(snapshot.canvas.frameRate, 1), 120))
        return tail - main > 0.5 / fps ? tail : main
    }

    // MARK: - build

    /// 命令の材料(シーン情報が揃ってから VideoCompositorInstruction にする)
    private struct InstructionSpec {
        let range: CMTimeRange
        let layers: [VideoCompositorClipLayer]
        let transition: VideoCompositorTransition?
    }

    /// duckingCaptions: BGM を下げる区間に使う字幕(書き出しで字幕を焼き込まないときに渡す。nil なら snapshot の字幕)
    static func build(_ snapshot: ProjectSnapshot, purpose: RenderPurpose,
        duckingCaptions: [SubtitleCue]? = nil,
        requireLUT: Bool = false) async throws -> BuiltComposition {
        guard !snapshot.clips.isEmpty else { throw CompositionBuilderError.noClips }
        if !waitsForAudioMaterials || purpose == .export || requireLUT {
            try await FilterLUT.prepare(FilterLUT.names(snapshot),
                required: purpose == .export || requireLUT)
            try Task.checkCancellation()
        }

        let size = renderSize(for: snapshot, purpose: purpose)
        let composition = AVMutableComposition()

        // メイン映像 A/B
        var mainTracks: [AVMutableCompositionTrack] = []
        for _ in 0..<2 {
            guard let track = composition.addMutableTrack(withMediaType: .video,
                                                          preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw CompositionBuilderError.cannotCreateTrack
            }
            mainTracks.append(track)
        }

        let layout = timelineLayout(for: snapshot)
        let clipOutputDurations = snapshot.clips.map { $0.outputDuration }

        // クリップ音声の A/B レーン(偶数クリップ → 0、奇数クリップ → 1)
        var clipLanes: [AudioLane?] = [nil, nil]
        var angleTracks: [AVMutableCompositionTrack] = []
        var nextAngleTrackIndex = 0
        var angleCache: [URL: CompositionAngleSource] = [:]
        // メインのクリップの素材(ファイルごとに 1 回だけ開く。読めなかったファイルも覚えておき、開き直さない)
        var videoSources: [URL: CompositionAngleSource] = [:]
        var failedVideoURLs: Set<URL> = []
        let fxPlan = FXPlan(snapshot)
        var audioSources: [URL: CompositionAudioSource] = [:]
        var failedAudioURLs: Set<URL> = []
        var angleInsertFailures = 0
        // 読めなかった素材(書き出しが止めて知らせる。プレビューでは使わない)
        var unreadable: [UnreadableMedia] = []
        var placeholder: CompositionAngleSource? = nil
        // 挿入に使う AVAssetTrack は元の AVAsset を弱くしか持たない。asset が先に解放されると挿入に失敗するので、
        // 作り終えるまでここで持っておく(なめらかスローのファイルなど、CompositionAngleSource に入らないもの)
        var retainedAssets: [AVAsset] = []
        var placeholderLoaded = false
        var layers: [VideoCompositorClipLayer?] = Array(repeating: nil, count: snapshot.clips.count)
        var hardCutBoundaries: [Double] = []
        var pictureCount = 0

        for (clipIndex, clip) in snapshot.clips.enumerated() {
            let placement = layout[clipIndex]
            let outStart = compositionTime(placement.start, method: .roundHalfAwayFromZero)
            let outEnd = compositionTime(placement.end, method: .roundHalfAwayFromZero)
            guard outEnd > outStart else { continue }
            let outDuration = outEnd - outStart
            let track = mainTracks[clipIndex % 2]
            let overlapIn = clipIndex > 0 ? max(0, layout[clipIndex - 1].end - placement.start) : 0
            let overlapOut = clipIndex + 1 < layout.count ? max(0, placement.end - layout[clipIndex + 1].start) : 0
            // 話を消さないつなぎ方: 切り替わりの前後に足す映像の長さ(出力の秒)
            let handleIn: Double = clipIndex > 0 ? contentHandle(from: snapshot.clips[clipIndex - 1], to: clip) : 0
            let handleOut: Double = clipIndex + 1 < snapshot.clips.count
                ? contentHandle(from: clip, to: snapshot.clips[clipIndex + 1]) : 0
            let handleInTime = compositionTime(handleIn, method: .roundHalfAwayFromZero)
            let handleOutTime = compositionTime(handleOut, method: .roundHalfAwayFromZero)
            if clipIndex > 0 && overlapIn <= 0.001 && handleIn <= 0.001 {
                hardCutBoundaries.append(placement.start)
            }

            // --- 静止画クリップ(映像ソース無し。黒のダミーで長さを確保)。
            //     話を消さないつなぎ方の前後は、同じ写真をそのまま見せる(ダミーをその分長くする)
            if let still = clip.stillImageURL {
                if !placeholderLoaded {
                    placeholderLoaded = true
                    placeholder = await loadPlaceholderSource()
                }
                let stillAt = outStart >= handleInTime ? outStart - handleInTime : outStart
                let placeholderID = insertPlaceholder(placeholder, into: track, at: stillAt,
                                                      duration: outEnd + handleOutTime - stillAt)
                layers[clipIndex] = VideoCompositorClipLayer(clipID: clip.id,
                                                             trackID: nil,
                                                             placeholderTrackID: placeholderID,
                                                             transform: .identity,
                                                             angleSegments: [],
                                                             stillImageURL: still,
                                                             filter: clip.filter,
                                                             geometry: clip.geometry,
                                                             animation: clip.animation,
                                                             speedSegments: [],
                                                             smoothSlow: false,
                                                             start: placement.start,
                                                             end: placement.end,
                                                             mask: clip.mask,
                                                             // フレーム保持の静止画は、止めた瞬間の自動リフレーム・手ぶれ補正の値を
                                                             // 固定の値として持っている(ContentView.freezeFrame。ふつうの写真は空)
                                                             reframe: clip.reframe,
                                                             stabilization: clip.stabilization,
                                                             enhance: clip.enhance,
                                                             parallax: clip.parallax,
                                                             reversedSourceDuration: nil,
                                                             subjectFlash: clip.subjectFlash,
                                                             retouch: ClipRetouch())  // レタッチは外した(前に付けた値も描かない)
                layers[clipIndex]?.backgroundRemoval = clip.backgroundRemoval
                layers[clipIndex]?.clipKeyframes = ClipKeyframeTrack(clip: clip, reversedActive: false)
                pictureCount += 1
                continue
            }

            // --- 映像ソース(逆再生なら逆再生済みファイル)
            let reversedActive = clip.isReversed && clip.reversedURL != nil
            let sourceURL = reversedActive ? (clip.reversedURL ?? clip.url) : clip.url
            // 同じファイルから切り出したクリップが何百あっても、ファイルを開いてトラックを読むのは 1 回にする
            // (無音カットのあとなど。前はクリップごとに開き直していて、プレビューの作り直しと書き出しの準備が遅かった)
            var cachedVideo: CompositionAngleSource? = videoSources[sourceURL]
            if cachedVideo == nil, !failedVideoURLs.contains(sourceURL) {
                cachedVideo = await loadVideoSource(sourceURL)
                if let cachedVideo {
                    videoSources[sourceURL] = cachedVideo
                } else {
                    failedVideoURLs.insert(sourceURL)
                }
            }
            guard let videoEntry = cachedVideo else {
                // 読めないクリップ: 黒
                unreadable.append(unreadableClip(clip, audio: snapshot.audio))
                if !placeholderLoaded {
                    placeholderLoaded = true
                    placeholder = await loadPlaceholderSource()
                }
                let placeholderID = insertPlaceholder(placeholder, into: track, at: outStart, duration: outDuration)
                layers[clipIndex] = blackLayer(for: clip, placeholderTrackID: placeholderID, placement: placement)
                continue
            }
            let sourceVideo: AVAssetTrack = videoEntry.track
            let trackRange: CMTimeRange = videoEntry.timeRange
            let mainTransform: CGAffineTransform = videoEntry.transform

            // ソース範囲(秒)。逆再生ファイルのタイムラインは反転済み(ファイルの 0 秒 = 逆にした範囲の終わり)
            var srcStartSec = clip.startTime
            var srcEndSec = clip.endTime
            if reversedActive {
                let coverEnd = clip.reversedCoverage.upperBound
                srcStartSec = coverEnd - clip.endTime
                srcEndSec = coverEnd - clip.startTime
            }
            let trackStartSec = max(0, trackRange.start.seconds)
            let trackEndSec = trackRange.end.seconds
            srcStartSec = max(srcStartSec, trackStartSec)
            if trackEndSec.isFinite { srcEndSec = min(srcEndSec, trackEndSec) }

            let plan = speedPlan(clip: clip,
                                 sourceStart: srcStartSec,
                                 sourceEnd: srcEndSec,
                                 trackRange: trackRange,
                                 outStart: outStart,
                                 outDuration: outDuration)
            guard srcEndSec - srcStartSec > 0.01, !plan.isEmpty else {
                if !placeholderLoaded {
                    placeholderLoaded = true
                    placeholder = await loadPlaceholderSource()
                }
                let placeholderID = insertPlaceholder(placeholder, into: track, at: outStart, duration: outDuration)
                layers[clipIndex] = blackLayer(for: clip, placeholderTrackID: placeholderID, placement: placement)
                continue
            }

            // --- なめらかスロー: コマを足した動画があれば、映像だけそちらを使う(音声・リフレームなどは元の素材の秒のまま)。
            //     ファイルの 0 秒 = 元素材の offset 秒なので、同じ範囲をずらして割り当て直す(ClipKeyframeModels.swift)
            var videoSource = sourceVideo
            var videoPlan = plan
            var videoTrackRange = trackRange
            var usesFlowFile = false
            if !reversedActive, let flow = clip.activeFlowSlow {
                let flowAsset = AVURLAsset(url: flow.url)
                retainedAssets.append(flowAsset)
                let flowTracks = (try? await flowAsset.loadTracks(withMediaType: .video)) ?? []
                if let flowTrack = flowTracks.first,
                   let flowRange = try? await flowTrack.load(.timeRange) {
                    let flowPlan = speedPlan(clip: clip,
                                             sourceStart: max(0, srcStartSec - flow.offset),
                                             sourceEnd: srcEndSec - flow.offset,
                                             trackRange: flowRange,
                                             outStart: outStart,
                                             outDuration: outDuration)
                    if !flowPlan.isEmpty {
                        videoSource = flowTrack
                        videoPlan = flowPlan
                        videoTrackRange = flowRange
                        usesFlowFile = true
                    }
                }
            }

            // --- 話を消さないつなぎ方: クリップの頭の前に、切り替わりの映像を足す(クリップの外側の映像。無ければ最初のコマを止める)
            if handleIn > 0.001, let first = videoPlan.first, outStart >= handleInTime {
                _ = insertHandle(into: track, source: videoSource, trackRange: videoTrackRange,
                                 sourceEdge: first.sourceRange.start.seconds, before: true,
                                 handle: handleIn, speed: first.speed,
                                 outDuration: handleInTime, at: outStart - handleInTime)
            }

            // --- メイン映像(等速区間ごとに挿入して長さを合わせる)
            var insertedAny = false
            var insertFailed = false
            for segment in videoPlan {
                if trackEnd(track) > segment.outRange.start { continue }
                compositionPad(track, to: segment.outRange.start)
                do {
                    try track.insertTimeRange(segment.sourceRange, of: videoSource, at: segment.outRange.start)
                } catch {
                    insertFailed = true
                    continue
                }
                if segment.outRange.duration != segment.sourceRange.duration {
                    track.scaleTimeRange(CMTimeRange(start: segment.outRange.start, duration: segment.sourceRange.duration),
                                         toDuration: segment.outRange.duration)
                }
                insertedAny = true
            }
            guard insertedAny else {
                // 映像を 1 つも入れられなかった(黒になる)。素材の映像を取り出せなかったときだけ、読めない素材として数える
                if insertFailed {
                    unreadable.append(unreadableClip(clip, audio: snapshot.audio))
                }
                if !placeholderLoaded {
                    placeholderLoaded = true
                    placeholder = await loadPlaceholderSource()
                }
                let placeholderID = insertPlaceholder(placeholder, into: track, at: outStart, duration: outDuration)
                layers[clipIndex] = blackLayer(for: clip, placeholderTrackID: placeholderID, placement: placement)
                continue
            }
            if trackEnd(track) < outEnd {
                compositionPad(track, to: outEnd)
            }
            // --- 話を消さないつなぎ方: クリップの終わりの後ろに、切り替わりの映像を足す(無ければ最後のコマを止める)
            if handleOut > 0.001, let last = videoPlan.last {
                _ = insertHandle(into: track, source: videoSource, trackRange: videoTrackRange,
                                 sourceEdge: last.sourceRange.end.seconds, before: false,
                                 handle: handleOut, speed: last.speed,
                                 outDuration: handleOutTime, at: outEnd)
            }

            // --- クリップ音声(マルチカムでもメインの音声。音量・ゲイン・J/L カット・速度・エフェクトを反映)
            //     10x より速い等速のクリップは音を入れない(聞き取れない音になるだけで、音の伸縮も 32 倍までしかできない)
            if !clip.isMuted && clip.hasAudio && clipAudioAudible(clip) {
                var audioURL = sourceURL
                var origin = CMTime.zero
                if clip.audio.effects.isIdentity {
                    AudioEffectsRenderer.heardOriginal(by: clip.id)
                } else {
                    if let f = await processedAudioURL(fxPlan, sourceURL, clip.audio.effects, clip.id, purpose) {
                        audioURL = f.url
                        origin = CMTime(seconds: f.start, preferredTimescale: timescale)
                    } else if purpose == .export || waitsForAudioMaterials,
                              snapshot.audio.originalVolume > 0.001, clip.audio.volume > 0.001 {
                        // 加工できなかった: 元の声のまま「書き出し完了」にしない(聞こえない音は数えない)
                        unreadable.append(UnreadableMedia(name: mediaName(clip.name, fallback: clip.url.lastPathComponent),
                                                          affectsAudio: true, isEffectFailure: true))
                    }
                }
                // 音声も、同じファイルは 1 回だけ開く(元の素材のままなら、映像で開いたものを使う)
                var cachedAudio: CompositionAudioSource? = audioSources[audioURL]
                if cachedAudio == nil, !failedAudioURLs.contains(audioURL) {
                    cachedAudio = await loadAudioSource(audioURL == sourceURL ? videoEntry.asset : (AVURLAsset(url: audioURL) as AVAsset))
                    if let cachedAudio {
                        audioSources[audioURL] = cachedAudio
                    } else {
                        failedAudioURLs.insert(audioURL)
                    }
                }
                // 音のトラックがあるはずなのに読めなかった: 無音のまま書き出さずに知らせる(音の無い素材・音量 0 は数えない)
                if cachedAudio == nil, snapshot.audio.originalVolume > 0.001, clip.audio.volume > 0.001 {
                    let audioTracks = try? await AVURLAsset(url: audioURL).loadTracks(withMediaType: .audio)
                    if audioTracks?.isEmpty != true {
                        unreadable.append(unreadableClip(clip, audio: snapshot.audio))
                    }
                }
                if let audioEntry = cachedAudio {
                    let sourceAudio: AVAssetTrack = audioEntry.track
                    let audioRange: CMTimeRange = audioEntry.timeRange
                    let laneIndex = clipIndex % 2
                    if clipLanes[laneIndex] == nil,
                       let laneTrack = composition.addMutableTrack(withMediaType: .audio,
                                                                   preferredTrackID: kCMPersistentTrackID_Invalid) {
                        clipLanes[laneIndex] = AudioLane(track: laneTrack)
                    }
                    if let lane = clipLanes[laneIndex] {
                        let gain = clip.audio.gain.isFinite ? max(0, clip.audio.gain) : 1
                        let clipVolume = clip.audio.volume.isFinite ? max(0, clip.audio.volume) : 1
                        let volume = min(snapshot.audio.originalVolume * gain * clipVolume, maxClipVolume)
                        // クリップ自身のフェード(出力の長さの半分まで)。トランジションの重なりで既にフェードしていれば長い方を使う。
                        // 話を消さないつなぎ方では、映像と同じく切り替わりの前後に素材の外側の音(のりしろ)を足し、
                        // 切り替わりを中心に前後のクリップの音を重ねて入れ替える(下の crossIn / crossOut)。
                        // のりしろの音が無いとき・速度カーブや逆再生のときは、切り替わりの位置でごく短いフェードで入れ替える
                        // (前は常にこちらで、映像はふわっと切り替わるのに音はブツッと切り替わっていた。1.12.114 まで)
                        let halfOut = outDuration.seconds / 2
                        // のりしろの音が無い側は、自分の音の中で短くフェードする(切り替わりの半分まで・最長 contentSoftFade)
                        let switchFadeIn = handleIn > 0.001
                            ? min(max(Self.contentSwitchFade, min(handleIn, Self.contentSoftFade)), halfOut) : 0
                        let switchFadeOut = handleOut > 0.001
                            ? min(max(Self.contentSwitchFade, min(handleOut, Self.contentSoftFade)), halfOut) : 0
                        let clipFadeIn = max(overlapIn, switchFadeIn, min(max(0, clip.audioFadeIn), halfOut))
                        let clipFadeOut = max(overlapOut, switchFadeOut, min(max(0, clip.audioFadeOut), halfOut))
                        if clip.speedCurve.enabled || reversedActive {
                            insertSegmentedAudio(plan,
                                                 sourceAudio: sourceAudio,
                                                 audioRange: audioRange,
                                                 lane: lane,
                                                 volume: volume,
                                                 fadeIn: clipFadeIn,
                                                 fadeOut: clipFadeOut)
                        } else if let first = plan.first {
                            let speed = max(clip.speed, 0.01)
                            let previousOut = clipIndex > 0 ? clipOutputDurations[clipIndex - 1] : 0
                            let nextOut = clipIndex + 1 < clipOutputDurations.count ? clipOutputDurations[clipIndex + 1] : 0
                            // 音を重ねて入れ替える側(話を消さないつなぎ方で、J / L カットを付けていない側)。
                            // のりしろの長さだけ、頭は前へ・終わりは後ろへ音を伸ばす(素材秒 = 出力秒 × 速度)
                            let userLead = clip.audio.audioLeadIn.isFinite && clip.audio.audioLeadIn > 0.01
                            let userTail = clip.audio.audioTailOut.isFinite && clip.audio.audioTailOut > 0.01
                            let crossIn = handleIn > 0.001 && !userLead
                            let crossOut = handleOut > 0.001 && !userTail
                            if let audioPlacement = clipAudioPlacement(audioRange: audioRange,
                                                                       srcStart: first.sourceRange.start - origin,
                                                                       srcEnd: first.sourceRange.end - origin,
                                                                       speed: speed,
                                                                       leadIn: crossIn ? handleIn * speed : clip.audio.audioLeadIn,
                                                                       tailOut: crossOut ? handleOut * speed : clip.audio.audioTailOut,
                                                                       cursor: outStart,
                                                                       maxLeadTimeline: previousOut,
                                                                       maxTailTimeline: nextOut,
                                                                       laneEnd: lane.end) {
                                // 実際に伸ばせた長さ(素材の外側に音が無ければ短くなる)。伸ばせた側は、切り替わりを中心に
                                // その 2 倍の長さで重ねて入れ替える(切り替わりの位置で前後とも約 0.7 の音量)
                                var fadeIn = clipFadeIn
                                var fadeOut = clipFadeOut
                                var curvedIn = false
                                var curvedOut = false
                                let userFadeIn = min(max(0, clip.audioFadeIn), halfOut)
                                let userFadeOut = min(max(0, clip.audioFadeOut), halfOut)
                                if crossIn {
                                    let extended = (outStart - audioPlacement.at).seconds
                                    if extended > 0.01 {
                                        fadeIn = max(extended * 2, userFadeIn)
                                        curvedIn = true
                                    }
                                }
                                if crossOut {
                                    let extended = ((audioPlacement.at + audioPlacement.outDuration) - outEnd).seconds
                                    if extended > 0.01 {
                                        fadeOut = max(extended * 2, userFadeOut)
                                        curvedOut = true
                                    }
                                }
                                compositionPad(lane.track, to: audioPlacement.at)
                                do {
                                    try lane.track.insertTimeRange(audioPlacement.sourceRange, of: sourceAudio, at: audioPlacement.at)
                                    if audioPlacement.outDuration != audioPlacement.sourceRange.duration {
                                        lane.track.scaleTimeRange(CMTimeRange(start: audioPlacement.at,
                                                                              duration: audioPlacement.sourceRange.duration),
                                                                  toDuration: audioPlacement.outDuration)
                                    }
                                    lane.addSegment(at: audioPlacement.at,
                                                    duration: audioPlacement.outDuration,
                                                    volume: volume,
                                                    fadeIn: fadeIn,
                                                    fadeOut: fadeOut,
                                                    curvedIn: curvedIn,
                                                    curvedOut: curvedOut)
                                } catch {
                                    // 音声が入らなくても映像は続行(書き出しでは読めない素材として知らせる)
                                    if volume > 0.001 { unreadable.append(unreadableClip(clip, audio: snapshot.audio)) }
                                }
                            }
                        }
                    }
                }
            }

            // --- マルチカム(逆再生中は使わない)
            var segments: [VideoCompositorAngleSegment] = []
            if clip.multicam.isActive && !reversedActive {
                let runs = compositionAngleRuns(multicam: clip.multicam,
                                                sourceStart: srcStartSec,
                                                sourceEnd: srcEndSec)
                for run in runs where run.angle > 0 && run.angle <= clip.multicam.angles.count {
                    let angle = clip.multicam.angles[run.angle - 1]

                    var source = angleCache[angle.url]
                    if source == nil {
                        source = await loadAngleSource(angle)
                        if let source { angleCache[angle.url] = source }
                    }
                    guard let angleSource = source else {
                        angleInsertFailures += 1
                        continue
                    }

                    // アングル素材上の範囲(素材の長さに収める。時計のずれの補正 rate も含めて対応させる)
                    var rangeStartSec = max(angle.angleTime(atMain: run.start), angleSource.timeRange.start.seconds)
                    var rangeEndSec = min(angle.angleTime(atMain: run.end), angleSource.timeRange.end.seconds)
                    guard rangeEndSec - rangeStartSec > 0.02 else { continue }

                    // 出力タイムライン上の位置(速度カーブを考慮)
                    guard let rawOutS = outputTime(forSource: angle.mainTime(atAngle: rangeStartSec), plan: plan),
                          let rawOutE = outputTime(forSource: angle.mainTime(atAngle: rangeEndSec), plan: plan),
                          rawOutE - rawOutS > 0.02 else { continue }
                    // 切替点をコマの頭にそろえる。止めた位置で「アングル」を押すと切替点がいま映っているコマの途中になり、
                    // そのコマ(止めている間に見えている絵)がメインのまま残って「押しても変わらない」ように見えていた
                    let sourcePerOutput = (rangeEndSec - rangeStartSec) / (rawOutE - rawOutS)
                    let frameRate = Double(min(max(snapshot.canvas.frameRate, 1), 120))
                    var outSSec = rawOutS
                    var outESec = rawOutE
                    if run.start > srcStartSec + 0.001 {
                        let snapped = max(frameStart(rawOutS, fps: frameRate), outStart.seconds)
                        let shifted = rangeStartSec - (rawOutS - snapped) * sourcePerOutput
                        if shifted >= angleSource.timeRange.start.seconds {
                            outSSec = snapped
                            rangeStartSec = shifted
                        }
                    }
                    if run.end < srcEndSec - 0.001 {
                        let snapped = frameStart(rawOutE, fps: frameRate)
                        if snapped > outSSec {
                            rangeEndSec -= (rawOutE - snapped) * sourcePerOutput
                            outESec = snapped
                        }
                    }
                    guard rangeEndSec - rangeStartSec > 0.02 else { continue }
                    let segOutStart = compositionTime(outSSec, method: .roundTowardNegativeInfinity)
                    var segOutEnd = compositionTime(outESec, method: .roundTowardNegativeInfinity)
                    if segOutEnd > outEnd { segOutEnd = outEnd }
                    guard (segOutEnd - segOutStart).seconds > 0.02 else { continue }
                    let segOut = segOutEnd - segOutStart

                    let angleTrackStart = angleSource.timeRange.start.convertScale(timescale, method: .roundTowardPositiveInfinity)
                    let angleTrackEnd = angleSource.timeRange.end.convertScale(timescale, method: .roundTowardZero)
                    /// 入れる部分(アングル素材の範囲 → 出力の範囲)
                    var angleParts: [(source: CMTimeRange, out: CMTimeRange)] = []
                    if plan.count > 1 {
                        // 速度カーブ: メインの映像・音と同じ区間ごとの速さで入れる(前は全体を同じ速さで伸び縮みさせていて、
                        // アングルの口の動きが声とずれていた)
                        for part in plan {
                            let from = max(part.outRange.start, segOutStart)
                            let to = min(part.outRange.end, segOutEnd)
                            guard to > from else { continue }
                            let mainStart = part.sourceRange.start.seconds + (from - part.outRange.start).seconds * part.speed
                            let mainEnd = part.sourceRange.start.seconds + (to - part.outRange.start).seconds * part.speed
                            let start = max(compositionTime(angle.angleTime(atMain: mainStart), method: .roundHalfAwayFromZero), angleTrackStart)
                            let end = min(compositionTime(angle.angleTime(atMain: mainEnd), method: .roundHalfAwayFromZero), angleTrackEnd)
                            guard end > start else { continue }
                            angleParts.append((source: CMTimeRange(start: start, end: end), out: CMTimeRange(start: from, end: to)))
                        }
                    } else {
                        let start = compositionTime(rangeStartSec, method: .roundTowardPositiveInfinity)
                        let end = min(compositionTime(rangeEndSec, method: .roundTowardZero), angleTrackEnd)
                        if end > start {
                            angleParts.append((source: CMTimeRange(start: start, end: end), out: CMTimeRange(start: segOutStart, duration: segOut)))
                        }
                    }
                    guard !angleParts.isEmpty else { continue }

                    // A/B 交互のアングルトラックへ配置
                    let slot = nextAngleTrackIndex % 2
                    if angleTracks.count <= slot {
                        guard let newTrack = composition.addMutableTrack(withMediaType: .video,
                                                                         preferredTrackID: kCMPersistentTrackID_Invalid) else {
                            continue
                        }
                        angleTracks.append(newTrack)
                    }
                    let angleTrack = angleTracks[slot]
                    if trackEnd(angleTrack) > segOutStart { continue }
                    var insertedRange: CMTimeRange? = nil
                    for part in angleParts {
                        compositionPad(angleTrack, to: part.out.start)
                        do {
                            try angleTrack.insertTimeRange(part.source, of: angleSource.track, at: part.out.start)
                        } catch {
                            print("[Multicam] アングルの区間を入れられませんでした: \(error)")
                            angleInsertFailures += 1
                            break
                        }
                        if part.out.duration != part.source.duration {
                            angleTrack.scaleTimeRange(CMTimeRange(start: part.out.start, duration: part.source.duration),
                                                      toDuration: part.out.duration)
                        }
                        insertedRange = CMTimeRange(start: insertedRange?.start ?? part.out.start, end: part.out.end)
                    }
                    guard let insertedRange else { continue }
                    nextAngleTrackIndex += 1
                    segments.append(VideoCompositorAngleSegment(
                        timeRange: insertedRange,
                        trackID: angleTrack.trackID,
                        transform: angleSource.transform))
                }
            }

            layers[clipIndex] = VideoCompositorClipLayer(
                clipID: clip.id,
                trackID: track.trackID,
                placeholderTrackID: nil,
                transform: mainTransform,
                angleSegments: segments,
                stillImageURL: nil,
                filter: clip.filter,
                geometry: clip.geometry,
                animation: clip.animation,
                speedSegments: plan.map {
                    VideoCompositorSpeedSegment(start: $0.outRange.start.seconds,
                                                end: $0.outRange.end.seconds,
                                                speed: $0.speed,
                                                sourceStart: $0.sourceRange.start.seconds)
                },
                smoothSlow: clip.speedCurve.enabled && clip.speedCurve.smoothSlow && !usesFlowFile,
                start: placement.start,
                end: placement.end,
                mask: clip.mask,
                reframe: clip.reframe,
                stabilization: clip.stabilization,
                enhance: clip.enhance,
                parallax: DepthParallax(),
                reversedSourceDuration: reversedActive ? clip.reversedCoverage.upperBound : nil,
                subjectFlash: clip.subjectFlash,
                retouch: ClipRetouch())  // レタッチは外した(前に付けた値も描かない)
            layers[clipIndex]?.backgroundRemoval = clip.backgroundRemoval
            layers[clipIndex]?.clipKeyframes = ClipKeyframeTrack(clip: clip, reversedActive: reversedActive)
            pictureCount += 1
        }

        guard pictureCount > 0 else {
            // どのクリップも読めなかったときは、読めなかった素材を持たせる(書き出しが名前を伝える。文言は noVideo と同じ)
            if !unreadable.isEmpty { throw CompositionBuilderError.unreadableMedia(unreadable) }
            throw CompositionBuilderError.noVideo
        }

        // トランジションで前後と重なる側のイン / アウトの動き(ふわっと・スライドなど)は描かない。
        // 重なりの間に「ふわっと」が黒へ溶けて、トランジションの途中で一度暗くなっていた。
        // ただし静止画のズームイン / ズームアウトは、クリップ全体のゆっくりしたズーム(Ken Burns。VideoCompositor.stillZoom)で
        // イン / アウトの動きとしては描かない(VideoCompositor が外す)ので残す。前はスライドショーの 2 枚目以降が止まった写真になっていた
        for i in layers.indices where i < layout.count && i < snapshot.clips.count {
            let isStill = layers[i]?.stillImageURL != nil
            // 話を消さないつなぎ方は重ならないが、切り替わりの前後で 2 つのクリップを混ぜるので同じように外す
            let transitionIn = i > 0 && (layout[i - 1].end - layout[i].start > 0.001
                || contentHandle(from: snapshot.clips[i - 1], to: snapshot.clips[i]) > 0.001)
            let transitionOut = i + 1 < layout.count && (layout[i].end - layout[i + 1].start > 0.001
                || contentHandle(from: snapshot.clips[i], to: snapshot.clips[i + 1]) > 0.001)
            if transitionIn,
               let type = layers[i]?.animation.inType, !(isStill && (type == .zoomIn || type == .zoomOut)) {
                layers[i]?.animation.inType = .none
            }
            if transitionOut,
               let type = layers[i]?.animation.outType, !(isStill && (type == .zoomIn || type == .zoomOut)) {
                layers[i]?.animation.outType = .none
            }
        }

        // --- 命令の区間(単独区間とトランジション区間を隙間なく並べる)
        var specs: [InstructionSpec] = []
        var cursor = CMTime.zero
        for i in 0..<layout.count {
            guard let layer = layers[i] else { continue }
            let placement = layout[i]
            // 次のクリップへの切り替わりの見た目の区間。
            // 前の方式: 2 つのクリップが重なる区間。話を消さないつなぎ方: 切れ目を中心に前後 contentHandle ずつ
            var transitionStart = placement.end
            var transitionEndSec = placement.end
            var nextLayer: VideoCompositorClipLayer? = nil
            if i + 1 < layout.count, i + 1 < snapshot.clips.count, let candidate = layers[i + 1] {
                let handle = contentHandle(from: snapshot.clips[i], to: snapshot.clips[i + 1])
                if handle > 0.001 {
                    transitionStart = placement.end - handle
                    transitionEndSec = placement.end + handle
                    nextLayer = candidate
                } else {
                    let overlap = max(0, placement.end - layout[i + 1].start)
                    if overlap > 0.001 {
                        transitionStart = layout[i + 1].start
                        transitionEndSec = placement.end
                        nextLayer = candidate
                    }
                }
            }
            let soloEnd = compositionTime(transitionStart, method: .roundHalfAwayFromZero)
            if soloEnd > cursor {
                specs.append(InstructionSpec(range: CMTimeRange(start: cursor, end: soloEnd), layers: [layer], transition: nil))
                cursor = soloEnd
            }
            if let nextLayer {
                let transitionEnd = compositionTime(transitionEndSec, method: .roundHalfAwayFromZero)
                if transitionEnd > cursor {
                    let transition = VideoCompositorTransition(type: snapshot.clips[i].transition.type,
                                                               start: transitionStart,
                                                               duration: transitionEndSec - transitionStart)
                    specs.append(InstructionSpec(range: CMTimeRange(start: cursor, end: transitionEnd),
                                                 layers: [layer, nextLayer],
                                                 transition: transition))
                    cursor = transitionEnd
                }
            }
        }
        guard !specs.isEmpty, cursor > .zero else { throw CompositionBuilderError.noVideo }
        // V1 より後ろへはみ出したオーバーレイ・声(ナレーション・読み上げ)の分は、黒の上にオーバーレイ(と文字など)だけを描く区間を足す
        // (声は前は映像の終わりで黙って切れていた。下の insertNarration は伸ばしたあとの長さまで入れる)
        let tailEnd = compositionTime(contentTailEnd(for: snapshot, mainEnd: cursor.seconds), method: .roundHalfAwayFromZero)
        // 丸めの差だけのはみ出し(1 コマの半分まで)では足さない(最後に黒の 1 コマが付かないように)
        let tailFPS = Double(min(max(snapshot.canvas.frameRate, 1), 120))
        if (tailEnd - cursor).seconds > 0.5 / tailFPS {
            specs.append(InstructionSpec(range: CMTimeRange(start: cursor, end: tailEnd), layers: [], transition: nil))
            cursor = tailEnd
        }
        let totalDuration = cursor
        let totalSeconds = totalDuration.seconds

        // 何も入らなかった映像トラックは外す
        for track in mainTracks where track.segments.isEmpty {
            composition.removeTrack(track)
        }

        // --- オーバーレイ(Bロール / ワイプ / 写真)
        var overlayLanes: [AudioLane] = []
        let overlayInfos = await insertOverlays(snapshot.overlays,
                                                into: composition,
                                                totalSeconds: totalSeconds,
                                                audioLanes: &overlayLanes,
                                                unreadable: &unreadable)

        // --- ナレーション
        var narrationLanes: [AudioLane] = []
        let narrationRanges = await insertNarration(snapshot.narration, fxPlan,
                                                    into: composition,
                                                    totalSeconds: totalSeconds,
                                                    purpose: purpose,
                                                    lanes: &narrationLanes,
                                                    unreadable: &unreadable)

        // --- 字幕・テロップが出るときの音(CaptionSound)。声ではないので BGM は下げない。
        // 段は別に取り、自分で置いた効果音・ナレーションが入る数を減らさない。重なりすぎて入らない分は黙って省く
        var appearLanes: [AudioLane] = []
        var appearUnreadable: [UnreadableMedia] = []
        _ = await insertNarration(CaptionSound.clips(subtitles: snapshot.subtitles, style: snapshot.subtitleStyle,
                                                     texts: snapshot.textClips, total: totalSeconds),
                                  fxPlan,
                                  into: composition,
                                  totalSeconds: totalSeconds,
                                  purpose: purpose,
                                  lanes: &appearLanes,
                                  unreadable: &appearUnreadable)
        unreadable.append(contentsOf: appearUnreadable.filter { !$0.isOverLimit })

        // --- BGM のうしろでずっと流す音(SoundBed)。これも声ではないので BGM は下げず、段も別に取る
        var bedLanes: [AudioLane] = []
        if let bed = snapshot.audio.bed {
            _ = await insertNarration(bed.clips(total: totalSeconds),
                                      fxPlan,
                                      into: composition,
                                      totalSeconds: totalSeconds,
                                      purpose: purpose,
                                      lanes: &bedLanes,
                                      unreadable: &unreadable)
        }

        // --- ドキュメンタリー風の仕上げ(全命令で共通のプレーンデータ)
        let documentaryInfo = DocumentaryRenderInfo(
            style: snapshot.documentary,
            titleCards: snapshot.titleCards
                .filter { $0.duration > 0 && $0.end > 0 && $0.start < totalSeconds }
                .sorted { $0.start < $1.start },
            lowerThirds: snapshot.lowerThirds
                .filter { $0.duration > 0 && $0.end > 0 && $0.start < totalSeconds }
                .sorted { $0.start < $1.start },
            totalDuration: totalSeconds,
            clipBoundaries: hardCutBoundaries)

        // --- 字幕(表示行は事前計算)
        let subtitles: [VideoCompositorSubtitle] = snapshot.subtitles.compactMap { (cue: SubtitleCue) -> VideoCompositorSubtitle? in
            guard cue.end > cue.start, cue.end > 0, cue.start < totalSeconds else { return nil }
            let style = cue.resolvedStyle(snapshot.subtitleStyle)
            let lines = cue.displayLines(mode: style.displayMode)
            guard !lines.isEmpty else { return nil }
            return VideoCompositorSubtitle(start: cue.start, end: cue.end, lines: lines,
                words: cue.words, originalText: cue.text,
                placement: cue.placement,
                individualStyle: cue.individualStyle == nil ? nil : style)
        }

        // 「ビート揺れ」「ズームパルス」を BGM の拍に合わせる(拍が分からないうちは 120 BPM のまま。BeatDetector.swift)
        let beatGrid = await BGMBeatGrid.grid(for: snapshot.audio.bgmURL,
                                              needed: snapshot.videoEffects.contains { $0.type.followsBGMBeat },
                                              waits: purpose == .export)
        let scene = VideoCompositorScene(
            renderSize: size,
            scaling: snapshot.canvas.scaling,
            subtitles: subtitles,
            subtitleStyle: snapshot.subtitleStyle,
            // テキストはトラック(段)の順に重ねる(V の番号が小さい段から。上の段ほど上に重なる)
            // (つなぎの前後に少し見えるクリップの外側の映像にも、モザイクをかける。MosaicCarry)
            textClips: Self.sortedByLane(MosaicCarry.coveringTransitions(snapshot.textClips, in: snapshot, layout: layout)
                .filter { $0.duration > 0 && $0.end > 0 && $0.start < totalSeconds },
                lanes: TimelineMetrics.textLanes(snapshot.textClips)),
            drawings: snapshot.drawings
                .filter { $0.duration > 0 && $0.end > 0 && $0.start < totalSeconds }
                .sorted { $0.start < $1.start },
            watermark: snapshot.watermark,
            documentary: documentaryInfo,
            postsFrames: purpose == .export,
            // オーバーレイもトラック(段)の順に重ねる(V2 → V3 …)
            mediaOverlays: Self.sortedOverlaysByLane(overlayInfos, lanes: TimelineMetrics.overlayLanes(snapshot.overlays)),
            totalDuration: totalSeconds,
            videoEffects: snapshot.videoEffects
                .filter { $0.duration > 0 && $0.end > 0 && $0.start < totalSeconds }
                .sorted { $0.start < $1.start }
                .map { BGMBeatGrid.applying(beatGrid, bgmOffset: snapshot.audio.bgmSourceStart,
                                            bgmStart: snapshot.audio.bgmRange(total: totalSeconds).start, to: $0) })

        // 「簡易高画質化」は書き出しの大きさで拡大かどうかを決める(プレビューは短辺 720 なので、書き出しだけ別のフィルタになっていた)
        scene.sharpenReferenceSize = renderSize(for: snapshot, purpose: .export)

        var instructions: [VideoCompositorInstruction] = specs.map {
            VideoCompositorInstruction(timeRange: $0.range, layers: $0.layers, transition: $0.transition, scene: scene)
        }

        // --- 音量(クリップ音声 / オーバーレイ音声 / ナレーション)
        var audioParameters: [AVMutableAudioMixInputParameters] = []
        for lane in clipLanes.compactMap({ $0 }) {
            if lane.isEmpty {
                composition.removeTrack(lane.track)
            } else {
                audioParameters.append(lane.makeParameters())
            }
        }
        for lane in overlayLanes + narrationLanes + appearLanes + bedLanes {
            if lane.isEmpty {
                composition.removeTrack(lane.track)
            } else {
                audioParameters.append(lane.makeParameters())
            }
        }

        // --- BGM(流す範囲の頭に曲の開始位置から置き、範囲が曲より長ければくり返す。くり返しのつなぎ目は短く重ねてクロスフェードする)
        let bgmSpan = snapshot.audio.bgmRange(total: totalSeconds)
        if let bgmURL = snapshot.audio.bgmURL, bgmSpan.end - bgmSpan.start > 0.1 {
            // BGM のファイルを読めなかった・1 つも入れられなかった(下で読めない素材として数える)
            var bgmUnreadable = false
            let bgmAsset = AVURLAsset(url: bgmURL)
            if let bgmSource = (try? await bgmAsset.loadTracks(withMediaType: .audio))?.first,
               let bgmRange = try? await bgmSource.load(.timeRange) {
                let bgmStart = bgmRange.start.convertScale(timescale, method: .roundTowardPositiveInfinity)
                let bgmEnd = bgmRange.end.convertScale(timescale, method: .roundTowardZero)
                let bgmLength = bgmEnd - bgmStart
                if bgmLength.seconds > 0.1 {
                    // 曲のどこから使うか(最後の 1 秒より後ろからは始めない)
                    let offsetSeconds = min(max(0, snapshot.audio.bgmSourceStart), max(0, bgmLength.seconds - 1))
                    let offset = compositionTime(offsetSeconds, method: .roundTowardZero)
                    // つなぎ目で重ねる長さ(曲が短いときは曲の 1/4 まで)。重ねるのでトラックを 2 本交互に使う
                    let crossfade = compositionTime(min(1.5, bgmLength.seconds / 4), method: .roundTowardZero)
                    var bgmTracks: [AVMutableCompositionTrack] = []
                    var pieces: [(trackIndex: Int, start: CMTime, end: CMTime)] = []
                    // 流す範囲(タイムライン上。一部だけのときは範囲の外は鳴らさない)
                    let spanStart = bgmSpan.start > 0 ? compositionTime(bgmSpan.start, method: .roundTowardZero) : CMTime.zero
                    let spanEnd = bgmSpan.end < totalSeconds ? compositionTime(bgmSpan.end, method: .roundTowardZero) : totalDuration
                    var t = spanStart
                    var sourceStart = bgmStart + offset
                    while t < spanEnd {
                        let available = bgmEnd - sourceStart
                        let remaining = spanEnd - t
                        let chunk = remaining < available ? remaining : available
                        guard chunk > .zero else { break }
                        let trackIndex = pieces.count % 2
                        if bgmTracks.count <= trackIndex {
                            guard let track = composition.addMutableTrack(withMediaType: .audio,
                                                                          preferredTrackID: kCMPersistentTrackID_Invalid) else { break }
                            bgmTracks.append(track)
                        }
                        let track = bgmTracks[trackIndex]
                        compositionPad(track, to: t)
                        do {
                            try track.insertTimeRange(CMTimeRange(start: sourceStart, duration: chunk),
                                                      of: bgmSource, at: t)
                        } catch {
                            // 最初の 1 つも入れられなかった(BGM が鳴らない)
                            if pieces.isEmpty { bgmUnreadable = true }
                            break
                        }
                        pieces.append((trackIndex: trackIndex, start: t, end: t + chunk))
                        let next = t + chunk
                        // 次のくり返しは、つなぎ目の分だけ前から重ねて始める(前は終わりの和音のすぐあとに頭から鳴った)
                        if next < spanEnd, next - crossfade > t {
                            t = next - crossfade
                        } else {
                            t = next
                        }
                        sourceStart = bgmStart
                    }
                    if !pieces.isEmpty {
                        let volume = snapshot.audio.bgmVolume
                        // 話している区間で BGM を下げる: キャプション・ナレーション(効果音は除く)と、クリップの声の区間
                        var speechRanges: [(start: Double, end: Double)] = (duckingCaptions ?? snapshot.subtitles)
                            .map { (start: $0.start, end: $0.end) }
                        speechRanges.append(contentsOf: narrationRanges)
                        if snapshot.documentary.autoDucking {
                            // 音を前に出すと決めた場面があれば、そこだけで下げる(ClipAudioSettings.leadsMusic)
                            let leading = heardRanges(snapshot, layout: layout) { $0.audio.leadsMusic ? [$0.startTime...max($0.startTime, $0.endTime)] : [] }
                            if leading.isEmpty {
                                speechRanges.append(contentsOf: await clipVoiceRanges(snapshot, layout: layout, purpose: purpose))
                            } else {
                                speechRanges.append(contentsOf: leading)
                            }
                        }
                        let duckIntervals: [(start: Double, end: Double)] = snapshot.documentary.autoDucking
                            ? compositionDuckIntervals(speechRanges, total: totalSeconds)
                            : []
                        // フェードイン・フェードアウトの長さ(秒。流す範囲の半分まで)。範囲の頭と終わりに掛ける
                        let spanStartSeconds = spanStart.seconds
                        let spanEndSeconds = spanEnd.seconds
                        let spanLength = max(0, spanEndSeconds - spanStartSeconds)
                        let bgmFadeIn = min(max(0, snapshot.audio.bgmFadeIn), spanLength / 2)
                        let bgmFadeOut = snapshot.audio.bgmFadeOut
                            ? min(max(0, snapshot.audio.bgmFadeOutSeconds), spanLength / 2)
                            : 0
                        // 重なっている所(前の部品の終わり〜次の部品の頭)
                        var overlaps: [(start: Double, end: Double)] = []
                        for i in 0..<max(0, pieces.count - 1) where pieces[i + 1].start < pieces[i].end {
                            overlaps.append((start: pieces[i + 1].start.seconds, end: pieces[i].end.seconds))
                        }
                        var edgePoints: [Double] = []
                        for overlap in overlaps {
                            edgePoints.append(overlap.start)
                            edgePoints.append(overlap.end)
                        }
                        for (trackIndex, track) in bgmTracks.enumerated() {
                            let mine = pieces.filter { $0.trackIndex == trackIndex }
                                .map { (start: $0.start.seconds, end: $0.end.seconds) }
                            guard !mine.isEmpty else {
                                composition.removeTrack(track)
                                continue
                            }
                            // このトラックの部品の中だけ鳴らし、重なる所では頭をフェードイン・終わりをフェードアウトする
                            let loopGain: (Double) -> Float = { time in
                                guard let piece = mine.first(where: { time >= $0.start - 0.0005 && time <= $0.end + 0.0005 }) else { return 0 }
                                var gain = 1.0
                                for overlap in overlaps where time >= overlap.start && time <= overlap.end {
                                    let length = max(overlap.end - overlap.start, 0.001)
                                    if abs(overlap.start - piece.start) < 0.002 {
                                        gain = min(gain, (time - overlap.start) / length)
                                    } else if abs(overlap.end - piece.end) < 0.002 {
                                        gain = min(gain, (overlap.end - time) / length)
                                    }
                                }
                                return Float(min(max(gain, 0), 1))
                            }
                            var points = edgePoints
                            for piece in mine {
                                points.append(piece.start)
                                points.append(piece.end)
                            }
                            let params = AVMutableAudioMixInputParameters(track: track)
                            compositionApplyBGMEnvelope(params,
                                                        volume: volume,
                                                        duckLevel: snapshot.documentary.duckingLevel,
                                                        intervals: duckIntervals,
                                                        start: spanStartSeconds,
                                                        total: spanEndSeconds,
                                                        fadeIn: bgmFadeIn,
                                                        fadeOut: bgmFadeOut,
                                                        gain: loopGain,
                                                        extraPoints: points)
                            audioParameters.append(params)
                        }
                    } else {
                        for track in bgmTracks {
                            composition.removeTrack(track)
                        }
                    }
                }
            } else {
                bgmUnreadable = true
            }
            // 音量を 0 にしているときは、鳴らないのは同じなので数えない
            if bgmUnreadable, snapshot.audio.bgmVolume > 0.001 {
                unreadable.append(UnreadableMedia(name: mediaName(snapshot.audio.bgmName, fallback: "BGM"), affectsAudio: true))
            }
        }

        // --- 命令の最終調整: コンポジション全長を隙間なく覆う
        var compositionDuration = composition.duration
        if compositionDuration < totalDuration, let first = mainTracks.first, !first.segments.isEmpty {
            compositionPad(first, to: totalDuration)
            compositionDuration = composition.duration
        }
        if compositionDuration > totalDuration, let last = instructions.last {
            instructions[instructions.count - 1] = last.withTimeRange(
                CMTimeRange(start: last.timeRange.start, end: compositionDuration))
        }

        let videoComposition = AVMutableVideoComposition()
        videoComposition.customVideoCompositorClass = VideoCompositor.self
        videoComposition.renderSize = size
        let fps = Int32(min(max(snapshot.canvas.frameRate, 1), 120))
        videoComposition.frameDuration = CMTime(value: 1, timescale: fps)
        videoComposition.instructions = instructions.map { $0 as AVVideoCompositionInstructionProtocol }

        var audioMix: AVAudioMix? = nil
        if !audioParameters.isEmpty {
            let mix = AVMutableAudioMix()
            mix.inputParameters = audioParameters
            audioMix = mix
        }

        let finalDuration = compositionDuration > totalDuration ? compositionDuration : totalDuration
        // 挿入はすべて終わっている。ここまで元の asset を確実に生かしておく
        withExtendedLifetime(angleCache) {}
        withExtendedLifetime(videoSources) {}
        withExtendedLifetime(audioSources) {}
        withExtendedLifetime(placeholder) {}
        withExtendedLifetime(retainedAssets) {}
        return BuiltComposition(composition: composition,
                                videoComposition: videoComposition,
                                audioMix: audioMix,
                                renderSize: size,
                                duration: finalDuration,
                                angleInsertFailures: angleInsertFailures,
                                unreadableMedia: unreadable)
    }

    // MARK: - 読めなかった素材

    /// 読めなかった素材の名前(付けた名前が空なら fallback)
    private static func mediaName(_ name: String?, fallback: String) -> String {
        let trimmed = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : trimmed
    }

    /// 読めなかったメインのクリップ。ミュート・音量 0・音声のないクリップは、音声だけの書き出しでは数えない(鳴らないのは同じ)
    private static func unreadableClip(_ clip: Clip, audio: AudioSettings) -> UnreadableMedia {
        UnreadableMedia(name: mediaName(clip.name, fallback: clip.url.lastPathComponent),
                        affectsAudio: !clip.isMuted && clip.hasAudio
                            && audio.originalVolume > 0.001 && clip.audio.volume > 0.001)
    }

    // MARK: - 速度(等速 / 速度カーブ)の区間計画

    /// 元素材上の範囲 → 出力上の範囲(等速区間)。speed は実効速度(ソース長 / 出力長)
    struct SpeedPlanSegment {
        let sourceRange: CMTimeRange
        let outRange: CMTimeRange
        let speed: Double
    }

    /// トリミング範囲 [sourceStart, sourceEnd) を出力 [outStart, outStart + outDuration) に割り当てる。
    /// 速度カーブが有効なら speedCurve.playbackSegments() の区間ごと(カーブの点を境目にし、区間の速さは調和平均。
    /// Clip.outputOffset / sourceTime も同じ区間を使うので、マーカー・字幕の位置と再生が一致する)、無効なら 1 区間(clip.speed)。
    /// 各区間の出力長は、合計がちょうど outDuration になるよう比例配分する(UI の配置と一致させる)
    private static func speedPlan(clip: Clip,
                                  sourceStart: Double,
                                  sourceEnd: Double,
                                  trackRange: CMTimeRange,
                                  outStart: CMTime,
                                  outDuration: CMTime) -> [SpeedPlanSegment] {
        let trimmed = sourceEnd - sourceStart
        guard trimmed > 0, outDuration > .zero else { return [] }

        let raw: [(from: Double, to: Double, speed: Double)]
        if clip.speedCurve.enabled {
            raw = clip.speedCurve.playbackSegments(trimmed: trimmed).map {
                (from: $0.fromPosition, to: $0.toPosition, speed: max($0.speed, 0.05))
            }
        } else {
            raw = [(from: 0, to: 1, speed: max(clip.speed, 0.01))]
        }
        let rawOut = raw.map { ($0.to - $0.from) * trimmed / $0.speed }
        let rawTotal = rawOut.reduce(0, +)
        guard rawTotal > 0, rawTotal.isFinite else { return [] }
        let factor = outDuration.seconds / rawTotal
        let outEnd = outStart + outDuration

        let trackStart = trackRange.start.convertScale(timescale, method: .roundTowardPositiveInfinity)
        let trackEndTime = trackRange.end.convertScale(timescale, method: .roundTowardZero)

        var result: [SpeedPlanSegment] = []
        var cursor = outStart
        var boundary = compositionTime(sourceStart, method: .roundHalfAwayFromZero)
        if boundary < trackStart { boundary = trackStart }
        for (i, seg) in raw.enumerated() {
            var nextBoundary: CMTime
            if i == raw.count - 1 {
                nextBoundary = compositionTime(sourceEnd, method: .roundTowardZero)
            } else {
                nextBoundary = compositionTime(sourceStart + seg.to * trimmed, method: .roundHalfAwayFromZero)
            }
            if nextBoundary > trackEndTime { nextBoundary = trackEndTime }
            let sStart = boundary
            let sEnd = nextBoundary
            if sEnd > boundary { boundary = nextBoundary }
            guard sEnd > sStart else { continue }

            var oEnd: CMTime
            if i == raw.count - 1 {
                oEnd = outEnd
            } else {
                oEnd = cursor + CMTime(seconds: rawOut[i] * factor, preferredTimescale: timescale)
            }
            if oEnd > outEnd { oEnd = outEnd }
            guard oEnd > cursor else { continue }
            let speed = (sEnd - sStart).seconds / (oEnd - cursor).seconds
            result.append(SpeedPlanSegment(sourceRange: CMTimeRange(start: sStart, end: sEnd),
                                           outRange: CMTimeRange(start: cursor, end: oEnd),
                                           speed: speed))
            cursor = oEnd
        }
        // 丸めで最後が足りないときは最後の区間を伸ばして出力長を揃える
        if let last = result.last, last.outRange.end < outEnd {
            let stretched = CMTimeRange(start: last.outRange.start, end: outEnd)
            let speed = last.sourceRange.duration.seconds / max(stretched.duration.seconds, 0.0001)
            result[result.count - 1] = SpeedPlanSegment(sourceRange: last.sourceRange, outRange: stretched, speed: speed)
        }
        return result
    }

    /// 元素材上の秒 → 出力タイムライン上の秒(区間計画に沿って線形に変換)
    private static func outputTime(forSource seconds: Double, plan: [SpeedPlanSegment]) -> Double? {
        guard let first = plan.first, let last = plan.last else { return nil }
        if seconds <= first.sourceRange.start.seconds { return first.outRange.start.seconds }
        if seconds >= last.sourceRange.end.seconds { return last.outRange.end.seconds }
        for seg in plan {
            let s0 = seg.sourceRange.start.seconds
            let s1 = seg.sourceRange.end.seconds
            if seconds >= s0 && seconds <= s1 {
                let o0 = seg.outRange.start.seconds
                let o1 = seg.outRange.end.seconds
                let t = s1 > s0 ? (seconds - s0) / (s1 - s0) : 0
                return o0 + (o1 - o0) * t
            }
        }
        return nil
    }

    /// 速度カーブ / 逆再生の音声: 映像と同じ区間計画で挿入する(J/L カットは無し)
    private static func insertSegmentedAudio(_ plan: [SpeedPlanSegment],
                                             sourceAudio: AVAssetTrack,
                                             audioRange: CMTimeRange,
                                             lane: AudioLane,
                                             volume: Float,
                                             fadeIn: Double,
                                             fadeOut: Double) {
        var firstAt: CMTime? = nil
        var lastEnd: CMTime? = nil
        for seg in plan {
            let inter = audioRange.intersection(seg.sourceRange)
            guard inter.isValid, !inter.isEmpty else { continue }
            let aStart = inter.start.convertScale(timescale, method: .roundTowardPositiveInfinity)
            let aEnd = inter.end.convertScale(timescale, method: .roundTowardZero)
            guard aEnd > aStart else { continue }
            let aDuration = aEnd - aStart
            let offsetInSegment = max(0, (aStart - seg.sourceRange.start).seconds) / max(seg.speed, 0.01)
            let at = seg.outRange.start + CMTime(seconds: offsetInSegment, preferredTimescale: timescale)
            if at < lane.end { continue }   // 同じレーンの前の音声に重なる
            var aOut = scaledDuration(aDuration, speed: seg.speed)
            if at + aOut > seg.outRange.end { aOut = seg.outRange.end - at }
            guard aOut > .zero else { continue }
            compositionPad(lane.track, to: at)
            do {
                try lane.track.insertTimeRange(CMTimeRange(start: aStart, duration: aDuration), of: sourceAudio, at: at)
            } catch {
                continue
            }
            if aOut != aDuration {
                lane.track.scaleTimeRange(CMTimeRange(start: at, duration: aDuration), toDuration: aOut)
            }
            if firstAt == nil { firstAt = at }
            lastEnd = at + aOut
        }
        if let firstAt, let lastEnd, lastEnd > firstAt {
            lane.addSegment(at: firstAt, duration: lastEnd - firstAt, volume: volume, fadeIn: fadeIn, fadeOut: fadeOut)
        }
    }

    // MARK: - 黒のダミー映像(静止画・読めないクリップ)

    /// 映像ソースの無い層(黒)
    private static func blackLayer(for clip: Clip,
                                   placeholderTrackID: CMPersistentTrackID?,
                                   placement: ClipPlacement) -> VideoCompositorClipLayer {
        VideoCompositorClipLayer(clipID: clip.id,
                                 trackID: nil,
                                 placeholderTrackID: placeholderTrackID,
                                 transform: .identity,
                                 angleSegments: [],
                                 stillImageURL: nil,
                                 filter: clip.filter,
                                 geometry: clip.geometry,
                                 animation: clip.animation,
                                 speedSegments: [],
                                 smoothSlow: false,
                                 start: placement.start,
                                 end: placement.end)
    }

    static func loadPlaceholderSource() async -> CompositionAngleSource? {
        guard let url = await CompositionPlaceholder.blackVideoURL() else { return nil }
        let asset = AVURLAsset(url: url)
        let tracks = (try? await asset.loadTracks(withMediaType: .video)) ?? []
        guard let track = tracks.first,
              let loaded = try? await track.load(.timeRange, .preferredTransform),
              loaded.0.duration > .zero else {
            // 組み立てを途中でやめただけなら、消さない(いまのプレビューが使っている)
            if !Task.isCancelled { CompositionPlaceholder.discard(url) }
            return nil
        }
        return CompositionAngleSource(asset: asset, track: track, timeRange: loaded.0, transform: loaded.1)
    }

    /// 黒のダミー映像を track の at から duration だけ入れる(フレームは描画に使わない)。
    /// 入れられたらそのトラック ID、入れられなければ空区間で長さだけ確保して nil
    /// 話を消さないつなぎ方で、音を入れ替えるときのごく短いフェード(秒)
    static let contentSwitchFade: Double = 0.04
    /// 素材の外側に音(のりしろ)が無い側のフェードの長さの上限(秒)。切り替わりの見た目の半分より長くはしない。
    /// 前は 0.04 秒で、ゆっくりした切り替わりでも音だけ一瞬で入れ替わっていた
    static let contentSoftFade: Double = 0.25

    /// 話を消さないつなぎ方の切り替わりの映像を足す。クリップの外側に映像があればそれを(速度に合わせて)、
    /// 足りない分は端のコマ(1/30 秒)を止めて、合わせて outDuration の長さにする。
    /// before: クリップの頭の前(sourceEdge より前の映像を at から outStart まで)。false: 終わりの後ろ(sourceEdge より後ろ)
    @discardableResult
    private static func insertHandle(into track: AVMutableCompositionTrack,
                                     source: AVAssetTrack,
                                     trackRange: CMTimeRange,
                                     sourceEdge: Double,
                                     before: Bool,
                                     handle: Double,
                                     speed: Double,
                                     outDuration: CMTime,
                                     at: CMTime) -> Bool {
        guard outDuration > .zero, handle > 0, trackEnd(track) <= at else { return false }
        let trackStart = max(0, trackRange.start.seconds)
        let trackEndSec = trackRange.end.seconds
        let need = handle * max(speed, 0.01)
        let frame = 1.0 / 30.0

        // 素材の [pieceStart, pieceStart + pieceLength) を pieceAt から out の長さで入れる(out が 0 なら何もしない)
        func insertPiece(_ pieceStart: Double, _ pieceLength: Double, at pieceAt: CMTime, out: CMTime) -> Bool {
            guard out > .zero else { return true }
            var length = pieceLength
            if trackEndSec.isFinite {
                length = min(length, trackEndSec - pieceStart)
            }
            guard length > 0.0005 else { return false }
            let srcRange = CMTimeRange(start: CMTime(seconds: pieceStart, preferredTimescale: 60000),
                                       duration: CMTime(seconds: length, preferredTimescale: 60000))
            compositionPad(track, to: pieceAt)
            do {
                try track.insertTimeRange(srcRange, of: source, at: pieceAt)
            } catch {
                return false
            }
            if srcRange.duration != out {
                track.scaleTimeRange(CMTimeRange(start: pieceAt, duration: srcRange.duration), toDuration: out)
            }
            return true
        }

        // クリップの外側に残っている映像の長さ(素材の秒。必要な長さまで)
        var available: Double = 0
        if before {
            available = sourceEdge - trackStart
        } else if trackEndSec.isFinite {
            available = trackEndSec - sourceEdge
        }
        if !available.isFinite { available = 0 }
        available = min(max(0, available), need)

        // 動く映像で埋める長さ(出力)。外側の映像が足りない分だけ、端のコマを止めて埋める
        // (前は少しでも足りないと、のりしろの全部を止めたコマにしていた)
        var moving = CMTime.zero
        if available >= need - 0.0005 {
            available = need
            moving = outDuration
        } else if available > 0.1, need > 0 {
            moving = CMTime(seconds: outDuration.seconds * available / need, preferredTimescale: timescale)
            if moving > outDuration { moving = outDuration }
            // 止める分が 1 コマにも満たないなら、ある映像だけで埋める(わずかに遅くなるだけ)
            if (outDuration - moving).seconds < 0.02 { moving = outDuration }
            // 動く分がごく短いなら、前と同じく全部を止めたコマにする
            if moving.seconds < 0.05 { moving = .zero }
        }
        if moving <= .zero { available = 0 }
        let hold = outDuration - moving

        if before {
            // 止めたコマ(残っている映像のいちばん前)→ 動く映像 → クリップの頭
            let movingStart = max(trackStart, sourceEdge - available)
            let holdOK = insertPiece(movingStart, frame, at: at, out: hold)
            let movingOK = insertPiece(movingStart, available, at: at + hold, out: moving)
            return holdOK && movingOK
        }
        // クリップの終わり → 動く映像 → 止めたコマ(残っている映像のいちばん後ろ)
        let movingOK = insertPiece(sourceEdge, available, at: at, out: moving)
        let holdOK = insertPiece(max(trackStart, sourceEdge + available - frame), frame, at: at + moving, out: hold)
        return movingOK && holdOK
    }

    private static func insertPlaceholder(_ source: CompositionAngleSource?,
                                          into track: AVMutableCompositionTrack,
                                          at: CMTime,
                                          duration: CMTime) -> CMPersistentTrackID? {
        guard duration > .zero else { return nil }
        let end = at + duration
        guard trackEnd(track) <= at else { return nil }
        if let source, source.timeRange.duration > .zero {
            let available = source.timeRange.duration
            let srcDuration = available < duration ? available : duration
            let srcRange = CMTimeRange(start: source.timeRange.start, duration: srcDuration)
            compositionPad(track, to: at)
            do {
                try track.insertTimeRange(srcRange, of: source.track, at: at)
                if srcDuration != duration {
                    track.scaleTimeRange(CMTimeRange(start: at, duration: srcDuration), toDuration: duration)
                }
                return track.trackID
            } catch {
                // 空区間で代用
            }
        }
        compositionPad(track, to: end)
        return nil
    }

    // MARK: - クリップ音声(ゲイン・J カット・L カット)

    private struct AudioPlacement {
        let sourceRange: CMTimeRange
        let at: CMTime
        let outDuration: CMTime
    }

    /// クリップ音声の配置を求める。
    /// - J カット(leadIn): 映像より前に音声を始める。素材の (startTime - leadIn) から取り、
    ///   タイムラインの (クリップ開始 - leadIn / speed) に置く(素材の先頭・タイムラインの先頭・前のクリップ長を越えない)
    /// - L カット(tailOut): 映像が終わった後も音声を続ける(素材の末尾・次のクリップ長を越えない)
    /// - 速度: 拡張したソース範囲をそのまま挿入し、長さを (ソース長 / speed) に縮めるので映像と正確に揃う
    /// - 同じレーンの前の音声と重なる分は先頭を削る
    private static func clipAudioPlacement(audioRange: CMTimeRange,
                                           srcStart: CMTime,
                                           srcEnd: CMTime,
                                           speed: Double,
                                           leadIn: Double,
                                           tailOut: Double,
                                           cursor: CMTime,
                                           maxLeadTimeline: Double,
                                           maxTailTimeline: Double,
                                           laneEnd: CMTime) -> AudioPlacement? {
        guard audioRange.isValid, !audioRange.isEmpty else { return nil }
        let srcStartSec = srcStart.seconds
        let srcEndSec = srcEnd.seconds
        let cursorSec = cursor.seconds
        let audioStartSec = max(0, audioRange.start.seconds)
        let audioEndSec = audioRange.end.seconds
        guard audioEndSec.isFinite, audioEndSec > audioStartSec else { return nil }

        // J カット(素材秒)。タイムライン上では lead / speed 秒だけ早く始まる
        var lead = (leadIn.isFinite && leadIn > 0) ? leadIn : 0
        lead = min(lead, srcStartSec - audioStartSec)
        lead = min(lead, cursorSec * speed)
        lead = min(lead, max(0, maxLeadTimeline) * speed)
        lead = max(0, lead)

        // L カット(素材秒)
        var tail = (tailOut.isFinite && tailOut > 0) ? tailOut : 0
        tail = min(tail, audioEndSec - srcEndSec)
        tail = min(tail, max(0, maxTailTimeline) * speed)
        tail = max(0, tail)

        var aStartSec = max(srcStartSec - lead, audioStartSec)
        let aEndSec = min(srcEndSec + tail, audioEndSec)

        // 同じレーンの前の音声と重ならないように(重なる分は先頭を削る)
        var atSec = cursorSec + (aStartSec - srcStartSec) / speed
        let laneEndSec = (laneEnd.isValid && laneEnd.isNumeric) ? laneEnd.seconds : 0
        if atSec < laneEndSec {
            aStartSec += (laneEndSec - atSec) * speed
            atSec = laneEndSec
        }
        if atSec < 0 {
            aStartSec += -atSec * speed
            atSec = 0
        }
        guard aEndSec - aStartSec > 0.01 else { return nil }

        let aStart = compositionTime(aStartSec, method: .roundTowardPositiveInfinity)
        let aEnd = compositionTime(aEndSec, method: .roundTowardZero)
        guard aEnd > aStart else { return nil }
        // 丸めた後のソース開始位置から、映像と揃う配置時刻を出し直す
        let alignedAtSec = max(laneEndSec, cursorSec + (aStart.seconds - srcStartSec) / speed)
        let at = compositionTime(max(0, alignedAtSec), method: .roundHalfAwayFromZero)
        let sourceDuration = aEnd - aStart
        let outDuration = scaledDuration(sourceDuration, speed: speed)
        guard outDuration > .zero else { return nil }
        return AudioPlacement(sourceRange: CMTimeRange(start: aStart, duration: sourceDuration),
                              at: at,
                              outDuration: outDuration)
    }

    // MARK: - オーバーレイ

    /// オーバーレイをコンポジションへ入れる(動画: 映像トラック + 音量 > 0 なら音声レーン。写真: トラックなし)。
    /// 戻り値はコンポジタ命令に渡すプレーンデータ(開始時刻順)。読めなかった素材は unreadable に足す
    private static func insertOverlays(_ overlays: [OverlayClip],
                                       into composition: AVMutableComposition,
                                       totalSeconds: Double,
                                       audioLanes: inout [AudioLane],
                                       unreadable: inout [UnreadableMedia]) async -> [VideoCompositorOverlay] {
        guard !overlays.isEmpty, totalSeconds > 0 else { return [] }
        var videoTracks: [AVMutableCompositionTrack] = []
        var result: [VideoCompositorOverlay] = []

        let sorted = overlays.sorted { $0.start < $1.start }
        for overlay in sorted {
            guard overlay.duration > 0.01, overlay.end > 0, overlay.start < totalSeconds else { continue }

            // タイムライン上の範囲(先頭より前・全体の終わりより後は切る)
            let speed = max(overlay.speed, 0.01)
            var timelineStart = overlay.start
            var sourceStartSec = max(0, overlay.sourceStart)
            if timelineStart < 0 {
                sourceStartSec += (-timelineStart) * (overlay.isImage ? 1 : speed)
                timelineStart = 0
            }
            let timelineEnd = min(overlay.end, totalSeconds)
            let timelineDuration = timelineEnd - timelineStart
            guard timelineDuration > 0.01 else { continue }

            // 読めなかったときに知らせる内容(音は動画で volume > 0 のときだけ鳴る)
            let unreadableOverlay = UnreadableMedia(name: mediaName(overlay.name, fallback: overlay.url.lastPathComponent),
                                                    affectsAudio: !overlay.isImage && overlay.volume > 0.001)

            if overlay.isImage {
                // 写真はここでは読まない(描くときにコンポジタが読む)。ファイルが無ければ映らないので、読めない素材として数える
                if overlay.url.isFileURL, !FileManager.default.fileExists(atPath: overlay.url.path) {
                    unreadable.append(unreadableOverlay)
                }
                result.append(VideoCompositorOverlay(overlay: overlay, trackID: nil))
                continue
            }

            // --- 動画オーバーレイ
            let asset = AVURLAsset(url: overlay.url)
            guard let sourceVideo = (try? await asset.loadTracks(withMediaType: .video))?.first,
                  let loaded = try? await sourceVideo.load(.timeRange, .preferredTransform) else {
                unreadable.append(unreadableOverlay)
                continue
            }
            let (trackRange, transform) = loaded
            let trackStart = trackRange.start.convertScale(timescale, method: .roundTowardPositiveInfinity)
            let trackEndTime = trackRange.end.convertScale(timescale, method: .roundTowardZero)

            var oSrcStart = compositionTime(sourceStartSec, method: .roundTowardPositiveInfinity)
            var oSrcEnd = compositionTime(sourceStartSec + timelineDuration * speed, method: .roundTowardZero)
            if oSrcStart < trackStart { oSrcStart = trackStart }
            if oSrcEnd > trackEndTime { oSrcEnd = trackEndTime }
            guard oSrcEnd > oSrcStart else { continue }
            let oSrcDuration = oSrcEnd - oSrcStart
            let outStart = compositionTime(timelineStart, method: .roundHalfAwayFromZero)
            let outDuration = scaledDuration(oSrcDuration, speed: speed)
            guard outDuration > .zero else { continue }

            // 空いている映像トラック(重なるオーバーレイはそれぞれ別のトラックへ)
            guard let track = availableVideoTrack(in: &videoTracks, at: outStart,
                                                  composition: composition, limit: overlayVideoTrackLimit) else {
                // 同時に重ねられる数を超えた: 黙って抜かずに知らせる
                unreadable.append(UnreadableMedia(name: unreadableOverlay.name, affectsAudio: unreadableOverlay.affectsAudio,
                                                  isOverLimit: true))
                continue
            }
            compositionPad(track, to: outStart)
            do {
                try track.insertTimeRange(CMTimeRange(start: oSrcStart, duration: oSrcDuration),
                                          of: sourceVideo, at: outStart)
            } catch {
                unreadable.append(unreadableOverlay)
                continue
            }
            if outDuration != oSrcDuration {
                track.scaleTimeRange(CMTimeRange(start: outStart, duration: oSrcDuration), toDuration: outDuration)
            }

            // --- 音声(volume > 0 のときだけ)
            if overlay.volume > 0.001,
               let sourceAudio = (try? await asset.loadTracks(withMediaType: .audio))?.first,
               let audioRange = try? await sourceAudio.load(.timeRange) {
                let inter = audioRange.intersection(CMTimeRange(start: oSrcStart, end: oSrcEnd))
                if inter.isValid && !inter.isEmpty {
                    let aStart = inter.start.convertScale(timescale, method: .roundTowardPositiveInfinity)
                    let aEnd = inter.end.convertScale(timescale, method: .roundTowardZero)
                    if aEnd > aStart {
                        let at = outStart + scaledDuration(aStart - oSrcStart, speed: speed)
                        let aDuration = aEnd - aStart
                        var aOut = scaledDuration(aDuration, speed: speed)
                        let outEnd = outStart + outDuration
                        if at + aOut > outEnd { aOut = outEnd - at }
                        let freeLane = aOut > .zero ? availableAudioLane(in: &audioLanes, at: at, composition: composition,
                                                                         limit: overlayAudioTrackLimit) : nil
                        if aOut > .zero, freeLane == nil {
                            unreadable.append(UnreadableMedia(name: unreadableOverlay.name, affectsAudio: true, isOverLimit: true))
                        }
                        if let lane = freeLane {
                            compositionPad(lane.track, to: at)
                            do {
                                try lane.track.insertTimeRange(CMTimeRange(start: aStart, duration: aDuration),
                                                               of: sourceAudio, at: at)
                                if aOut != aDuration {
                                    lane.track.scaleTimeRange(CMTimeRange(start: at, duration: aDuration),
                                                              toDuration: aOut)
                                }
                                lane.addVolume(min(max(overlay.volume, 0), 1), at: at)
                            } catch {
                                // 音声が入らなくても映像は続行(書き出しでは読めない素材として知らせる)
                                unreadable.append(unreadableOverlay)
                            }
                        }
                    }
                }
            }

            result.append(VideoCompositorOverlay(overlay: overlay, trackID: track.trackID, preferredTransform: transform))
        }
        return result
    }

    // MARK: - トラック(段)の順

    /// テキストを段の小さい順(同じ段なら開始の早い順)に並べる
    static func sortedByLane(_ clips: [TextClip], lanes: [UUID: Int]) -> [TextClip] {
        clips.sorted { a, b in
            let laneA = lanes[a.id] ?? 0
            let laneB = lanes[b.id] ?? 0
            if laneA != laneB { return laneA < laneB }
            return a.start < b.start
        }
    }

    /// オーバーレイを段の小さい順(同じ段なら元の並び順)に並べる
    static func sortedOverlaysByLane(_ overlays: [VideoCompositorOverlay], lanes: [UUID: Int]) -> [VideoCompositorOverlay] {
        overlays.enumerated().sorted { a, b in
            let laneA = lanes[a.element.id] ?? 0
            let laneB = lanes[b.element.id] ?? 0
            if laneA != laneB { return laneA < laneB }
            return a.offset < b.offset
        }.map { $0.element }
    }

    // MARK: - ナレーション

    /// ナレーションを音声レーンへ入れる(音声エフェクトは処理済みファイルがあればそれを使う)。
    /// 戻り値はダッキング用の区間(タイムライン秒)。読めなかった音声(ナレーション・効果音・追加の曲)は unreadable に足す
    private static func insertNarration(_ clips: [NarrationClip], _ fxPlan: FXPlan,
                                        into composition: AVMutableComposition,
                                        totalSeconds: Double,
                                        purpose: RenderPurpose,
                                        lanes: inout [AudioLane],
                                        unreadable: inout [UnreadableMedia]) async -> [(start: Double, end: Double)] {
        guard !clips.isEmpty, totalSeconds > 0 else { return [] }
        var ranges: [(start: Double, end: Double)] = []
        var sources: [URL: CompositionAudioSource] = [:]
        var failedURLs: Set<URL> = []
        // 挿入が終わるまで素材を生かしておく(トラックは素材を弱くしか持たない)
        defer { withExtendedLifetime(sources) {} }
        let sorted = clips.sorted { $0.start < $1.start }
        for clip in sorted {
            guard clip.duration > 0.01, clip.end > 0, clip.start < totalSeconds else { continue }
            // 音量 0 のものは鳴らないので、同時に鳴らせる数を使わない
            if clip.effectiveVolume.isFinite, clip.effectiveVolume <= 0.001 { continue }

            var timelineStart = clip.start
            var sourceStartSec = max(0, clip.sourceStart)
            if timelineStart < 0 {
                sourceStartSec += -timelineStart
                timelineStart = 0
            }
            let timelineEnd = min(clip.end, totalSeconds)
            let timelineDuration = timelineEnd - timelineStart
            guard timelineDuration > 0.01 else { continue }

            var url = clip.url
            if clip.effects.isIdentity {
                AudioEffectsRenderer.heardOriginal(by: clip.id)
            } else {
                if let f = await processedAudioURL(fxPlan, clip.url, clip.effects, clip.id, purpose) {
                    url = f.url
                    sourceStartSec -= f.start
                } else if purpose == .export || waitsForAudioMaterials {
                    // 加工できなかった: 元の声のまま「書き出し完了」にしない(音量 0 のものは上で飛ばしている)
                    unreadable.append(UnreadableMedia(name: mediaName(clip.name, fallback: clip.url.lastPathComponent),
                                                      affectsAudio: true, isEffectFailure: true))
                }
            }
            // 読めなかったときに知らせる内容(音量を 0 にしているものは、鳴らないのは同じなので数えない)
            let unreadableSound = UnreadableMedia(name: mediaName(clip.name, fallback: clip.url.lastPathComponent),
                                                  affectsAudio: true)
            let countsIfUnreadable = !(clip.effectiveVolume.isFinite && clip.effectiveVolume <= 0.001)
            // 同じファイル(くり返し置いた効果音・分けて切った音声など)は 1 回だけ開く
            var cachedAudio: CompositionAudioSource? = sources[url]
            if cachedAudio == nil, !failedURLs.contains(url) {
                cachedAudio = await loadAudioSource(AVURLAsset(url: url))
                if let cachedAudio {
                    sources[url] = cachedAudio
                } else {
                    failedURLs.insert(url)
                }
            }
            guard let audioEntry = cachedAudio else {
                if countsIfUnreadable { unreadable.append(unreadableSound) }
                continue
            }
            let sourceAudio: AVAssetTrack = audioEntry.track
            let audioRange: CMTimeRange = audioEntry.timeRange
            let requested = CMTimeRange(start: compositionTime(sourceStartSec, method: .roundTowardPositiveInfinity),
                                        end: compositionTime(sourceStartSec + timelineDuration, method: .roundTowardZero))
            let inter = audioRange.intersection(requested)
            guard inter.isValid, !inter.isEmpty else { continue }
            let aStart = inter.start.convertScale(timescale, method: .roundTowardPositiveInfinity)
            let aEnd = inter.end.convertScale(timescale, method: .roundTowardZero)
            guard aEnd > aStart else { continue }
            let aDuration = aEnd - aStart
            // 素材の先頭が足りない分だけ後ろへずれる
            let at = compositionTime(timelineStart + (aStart.seconds - sourceStartSec), method: .roundHalfAwayFromZero)

            guard let lane = availableAudioLane(in: &lanes, at: at,
                                                composition: composition, limit: narrationTrackLimit) else {
                unreadable.append(UnreadableMedia(name: unreadableSound.name, affectsAudio: true, isOverLimit: true))
                continue
            }
            compositionPad(lane.track, to: at)
            do {
                try lane.track.insertTimeRange(CMTimeRange(start: aStart, duration: aDuration), of: sourceAudio, at: at)
            } catch {
                if countsIfUnreadable { unreadable.append(unreadableSound) }
                continue
            }
            let volume = clip.effectiveVolume
            // フェードイン・フェードアウト(長さの半分まで。addSegment の中で収める)
            lane.addSegment(at: at,
                            duration: aDuration,
                            volume: volume.isFinite ? min(max(volume, 0), maxClipVolume) : 1,
                            fadeIn: max(0, clip.fadeIn),
                            fadeOut: max(0, clip.fadeOut))
            // 映像から分けた音声は元のクリップの音と同じ扱い(BGM を下げない)。
            // 効果音も話し声ではないので数えない(前は効果音のたびに BGM が沈んでいた)
            let isSoundEffect = clip.soundRecipeID != nil || SoundEffectLibrary.isGenerated(clip.url)
            if clip.track == nil && !isSoundEffect && !clip.isMusic {
                ranges.append((start: at.seconds, end: (at + aDuration).seconds))
            }
        }
        return ranges
    }

    // MARK: - 音声効果・声の区間(無ければ作る)

    /// 部品 item(クリップ・追加した音)の、音声効果の処理済みファイル。無ければ、書き出しは作り終えるのを待ち、
    /// プレビューは裏で作る(できたら .compositionMaterialsDidChange でプレビューを作り直す。それまでは、いま鳴らしている音か元の音)
    private static func processedAudioURL(_ plan: FXPlan, _ url: URL, _ fx: AudioEffects, _ item: UUID,
        _ purpose: RenderPurpose) async -> FXPlan.File? {
        let k = FXPlan.Key(url: url, fx: fx)
        let waits = purpose == .export || waitsForAudioMaterials
        let found: FXPlan.Found
        if let known = plan.found[k] {
            found = known
        } else {
            let r = await plan.resolve(k)
            let file: URL? = await FXPlan.$span.withValue(r) {
                if let hit = AudioEffectsRenderer.cachedProcessedURL(for: url, effects: fx) { return hit }
                if waits {
                    if let made = try? await AudioEffectsRenderer.processedURL(for: url, effects: fx) { return made }
                    // 一時的な失敗(メモリ不足など)のことがあるので、もう一度だけ試す。
                    // それでもだめなら nil(呼び出し側が、書き出す前に止めて知らせる)
                    if Task.isCancelled { return nil }
                    return try? await AudioEffectsRenderer.processedURL(for: url, effects: fx)
                }
                // もう古い作品のプレビューなら、始めない
                if !Task.isCancelled { AudioEffectsRenderer.prepareInBackground(url, effects: fx) }
                return nil
            }
            found = (file, r)
            plan.found[k] = found
        }
        if waits { return found.url.map { ($0, found.range?.lowerBound ?? 0) } }
        return AudioEffectsRenderer.heard(found, k, by: item)
    }

    /// クリップの音の中で声が続いている区間(出力タイムライン秒)。音から見つけた声の区間(HighlightAnalyzer)を使うので、
    /// キャプションが無い所でも話している間は BGM を下げる。まだ解析していないクリップは、書き出しは待って解析し、
    /// プレビューは裏で解析する(できたら作り直す)
    private static func clipVoiceRanges(_ snapshot: ProjectSnapshot, layout: [ClipPlacement],
                                        purpose: RenderPurpose) async -> [(start: Double, end: Double)] {
        guard snapshot.audio.originalVolume > 0.01 else { return [] }
        if purpose == .export || waitsForAudioMaterials {
            await DuckingVoicePrep.prepare(snapshot)
        } else {
            DuckingVoicePrep.prepareInBackground(snapshot)
        }
        return heardRanges(snapshot, layout: layout) { HighlightAnalyzer.voiceRuns(for: $0.id) }
    }

    /// クリップごとの区間(元素材の秒。声の区間など)を、出来上がりの動画の秒にする。音の出ないクリップの分は入れない
    static func heardRanges(_ snapshot: ProjectSnapshot, layout: [ClipPlacement],
                            runs: (Clip) -> [ClosedRange<Double>]) -> [(start: Double, end: Double)] {
        guard snapshot.audio.originalVolume > 0.01 else { return [] }
        var result: [(start: Double, end: Double)] = []
        for (index, clip) in snapshot.clips.enumerated() where index < layout.count {
            guard !clip.isMuted, clip.hasAudio, !clip.isStill, clip.audio.volume > 0.01, clip.trimmedDuration > 0,
                  clipAudioAudible(clip) else { continue }
            let placement = layout[index]
            let reversed = clip.isReversed && clip.reversedURL != nil
            for run in runs(clip) {
                let lo = max(run.lowerBound, clip.startTime)
                let hi = min(run.upperBound, clip.endTime)
                guard hi > lo else { continue }
                // 逆再生は元素材の鏡像の位置に映る
                let a = clip.outputOffset(atSourceTime: reversed ? clip.startTime + clip.endTime - hi : lo)
                let b = clip.outputOffset(atSourceTime: reversed ? clip.startTime + clip.endTime - lo : hi)
                guard b > a else { continue }
                result.append((start: placement.start + a, end: placement.start + b))
            }
        }
        return result
    }

    // MARK: - トラックのプール

    /// 末尾が time 以前の映像トラックを返す。無ければ limit まで新しく作る
    private static func availableVideoTrack(in tracks: inout [AVMutableCompositionTrack],
                                            at time: CMTime,
                                            composition: AVMutableComposition,
                                            limit: Int) -> AVMutableCompositionTrack? {
        for track in tracks where trackEnd(track) <= time {
            return track
        }
        guard tracks.count < limit,
              let track = composition.addMutableTrack(withMediaType: .video,
                                                      preferredTrackID: kCMPersistentTrackID_Invalid) else {
            return nil
        }
        tracks.append(track)
        return track
    }

    /// 末尾が time 以前の音声レーンを返す。無ければ limit まで新しく作る
    private static func availableAudioLane(in lanes: inout [AudioLane],
                                           at time: CMTime,
                                           composition: AVMutableComposition,
                                           limit: Int) -> AudioLane? {
        for lane in lanes where lane.end <= time {
            return lane
        }
        guard lanes.count < limit,
              let track = composition.addMutableTrack(withMediaType: .audio,
                                                      preferredTrackID: kCMPersistentTrackID_Invalid) else {
            return nil
        }
        let lane = AudioLane(track: track)
        lanes.append(lane)
        return lane
    }

    /// 1 本の音声トラックと、その上に置いた区間ごとの音量(段階的な設定とランプ。時刻は昇順)
    private final class AudioLane {
        let track: AVMutableCompositionTrack

        private enum Event {
            case set(time: CMTime, volume: Float)
            case ramp(range: CMTimeRange, from: Float, to: Float)
        }

        private var events: [Event] = []
        /// 最後に設定した時刻(AVAudioMix は昇順・重なりなしを要求する)
        private var lastTime: CMTime = .zero

        init(track: AVMutableCompositionTrack) {
            self.track = track
        }

        var end: CMTime {
            let e = track.timeRange.end
            return (e.isValid && e.isNumeric) ? e : .zero
        }

        var isEmpty: Bool { events.isEmpty }

        /// time 以降の音量(時刻は昇順に追加する)
        func addVolume(_ volume: Float, at time: CMTime) {
            guard events.isEmpty || time >= lastTime else { return }
            events.append(.set(time: time, volume: volume))
            lastTime = time
        }

        /// 等パワーの曲線を何本の直線でならすか
        private static let curveSteps = 4

        /// 等パワーのフェードイン(0...1 の進み具合 → 0...1 の音量)。重ねて入れ替える 2 つの音の大きさの和がへこまない
        private static func equalPower(_ progress: Double) -> Float {
            Float(sin(min(max(progress, 0), 1) * .pi / 2))
        }

        /// range を from から to へ変える。curved なら等パワーの曲線(curveSteps 本の直線)で
        private func appendRamp(_ range: CMTimeRange, from: Float, to: Float, curved: Bool) {
            guard curved else {
                events.append(.ramp(range: range, from: from, to: to))
                lastTime = range.end
                return
            }
            let steps = Self.curveSteps
            let rising = to >= from
            let total = range.duration.seconds
            var previousTime = range.start
            var previousVolume = from
            for k in 1...steps {
                let progress = Double(k) / Double(steps)
                let shape = rising ? Self.equalPower(progress) : Self.equalPower(1 - progress)
                let volume = rising ? to * shape : from * shape
                let time = k == steps ? range.end
                    : range.start + CMTime(seconds: total * progress, preferredTimescale: CompositionBuilder.timescale)
                guard time > previousTime else { continue }
                events.append(.ramp(range: CMTimeRange(start: previousTime, end: time), from: previousVolume, to: volume))
                previousTime = time
                previousVolume = volume
            }
            lastTime = range.end
        }

        /// at から duration の区間を volume にし、先頭 fadeIn 秒でフェードイン・末尾 fadeOut 秒でフェードアウトする。
        /// curvedIn / curvedOut: そのフェードを等パワーの曲線にする(前後のクリップの音を重ねて入れ替えるとき)
        func addSegment(at: CMTime, duration: CMTime, volume: Float, fadeIn: Double, fadeOut: Double,
                        curvedIn: Bool = false, curvedOut: Bool = false) {
            guard duration > .zero, events.isEmpty || at >= lastTime else { return }
            let durationSec = duration.seconds
            let fin = (fadeIn.isFinite && fadeIn > 0.01) ? min(fadeIn, durationSec / 2) : 0
            let fout = (fadeOut.isFinite && fadeOut > 0.01) ? min(fadeOut, durationSec / 2) : 0
            let end = at + duration

            if fin > 0 {
                let range = CMTimeRange(start: at, duration: CMTime(seconds: fin, preferredTimescale: CompositionBuilder.timescale))
                appendRamp(range, from: 0, to: volume, curved: curvedIn)
            } else {
                events.append(.set(time: at, volume: volume))
                lastTime = at
            }
            if fout > 0 {
                let start = end - CMTime(seconds: fout, preferredTimescale: CompositionBuilder.timescale)
                if start >= lastTime && end > start {
                    appendRamp(CMTimeRange(start: start, end: end), from: volume, to: 0, curved: curvedOut)
                }
            }
        }

        func makeParameters() -> AVMutableAudioMixInputParameters {
            let params = AVMutableAudioMixInputParameters(track: track)
            params.audioTimePitchAlgorithm = .spectral
            if let first = events.first {
                switch first {
                case .set(let time, let volume):
                    if time > .zero { params.setVolume(volume, at: .zero) }
                case .ramp(let range, _, _):
                    if range.start > .zero { params.setVolume(0, at: .zero) }
                }
            }
            for event in events {
                switch event {
                case .set(let time, let volume):
                    params.setVolume(volume, at: time)
                case .ramp(let range, let from, let to):
                    params.setVolumeRamp(fromStartVolume: from, toEndVolume: to, timeRange: range)
                }
            }
            return params
        }
    }

    // MARK: - オートダッキング

    /// 話している区間(字幕・ナレーション)を [0, total] に収め、0.6 秒未満の隙間は結合する
    private static func compositionDuckIntervals(_ ranges: [(start: Double, end: Double)],
                                                 total: Double) -> [(start: Double, end: Double)] {
        guard total > 0 else { return [] }
        let sorted = ranges
            .filter { $0.end > $0.start && $0.end > 0 && $0.start < total }
            .sorted { $0.start < $1.start }
        var result: [(start: Double, end: Double)] = []
        for range in sorted {
            let s = max(0, range.start)
            let e = min(total, range.end)
            guard e > s else { continue }
            if let last = result.last, s - last.end < 0.6 {
                result[result.count - 1] = (start: last.start, end: max(last.end, e))
            } else {
                result.append((start: s, end: e))
            }
        }
        return result
    }

    /// ダッキング(0.3 秒のランプ)と最初のフェードイン・最後のフェードアウト(秒。0 = なし)を、重ならない連続ランプとして設定する。
    /// start〜total は BGM を流す範囲(タイムライン上の秒)。フェードは範囲の頭と終わりに掛ける
    private static func compositionApplyBGMEnvelope(_ params: AVMutableAudioMixInputParameters,
                                                    volume: Float,
                                                    duckLevel: Float,
                                                    intervals: [(start: Double, end: Double)],
                                                    start rangeStart: Double = 0,
                                                    total: Double,
                                                    fadeIn: Double,
                                                    fadeOut: Double,
                                                    gain: @escaping (Double) -> Float = { _ in 1 },
                                                    extraPoints: [Double] = []) {
        let ramp = 0.3
        let ducked = volume * min(max(duckLevel, 0), 1)
        let rangeStart = min(max(0, rangeStart), total)
        let rangeLength = max(0, total - rangeStart)
        let fadeInLength = fadeIn > 0.01 ? min(fadeIn, rangeLength / 2) : 0
        let fadeLength = fadeOut > 0.01 ? min(fadeOut, rangeLength / 2) : 0
        let fadeInEnd = rangeStart + fadeInLength
        let fadeStart = total - fadeLength

        // ダッキングのみを反映した音量
        func duckedVolume(_ t: Double) -> Float {
            var v = volume
            for iv in intervals {
                if t >= iv.start && t <= iv.end { return ducked }
                if t < iv.start && t > iv.start - ramp {
                    let p = Float((iv.start - t) / ramp)
                    v = min(v, ducked + (volume - ducked) * p)
                } else if t > iv.end && t < iv.end + ramp {
                    let p = Float((t - iv.end) / ramp)
                    v = min(v, ducked + (volume - ducked) * p)
                }
            }
            return v
        }
        // フェードイン・フェードアウトも掛けた最終音量
        func finalVolume(_ t: Double) -> Float {
            // くり返しのつなぎ目のクロスフェード(gain)も掛ける
            var v = duckedVolume(t) * gain(t)
            if fadeInLength > 0 && t < fadeInEnd {
                v *= Float(max(0, (t - rangeStart) / fadeInLength))
            }
            if fadeLength > 0 && t > fadeStart {
                v *= Float(max(0, (total - t) / fadeLength))
            }
            return v
        }

        var candidates: [Double] = [rangeStart, total]
        for iv in intervals {
            candidates.append(iv.start - ramp)
            candidates.append(iv.start)
            candidates.append(iv.end)
            candidates.append(iv.end + ramp)
        }
        if fadeInLength > 0 { candidates.append(fadeInEnd) }
        if fadeLength > 0 { candidates.append(fadeStart) }
        candidates.append(contentsOf: extraPoints)
        let clampedTimes = candidates.map { min(max($0, rangeStart), total) }.sorted()
        var points: [Double] = []
        for t in clampedTimes {
            if let last = points.last, t - last < 0.002 { continue }
            points.append(t)
        }

        params.setVolume(finalVolume(rangeStart), at: .zero)
        guard points.count >= 2 else { return }
        for i in 0..<(points.count - 1) {
            let a = points[i]
            let b = points[i + 1]
            let start = CMTime(seconds: a, preferredTimescale: timescale)
            let end = CMTime(seconds: b, preferredTimescale: timescale)
            guard end > start else { continue }
            params.setVolumeRamp(fromStartVolume: finalVolume(a),
                                 toEndVolume: finalVolume(b),
                                 timeRange: CMTimeRange(start: start, end: end))
        }
    }

    // MARK: - ヘルパー

    private static func compositionTime(_ seconds: Double, method: CMTimeRoundingMethod) -> CMTime {
        guard seconds.isFinite else { return .zero }
        return CMTime(seconds: max(0, seconds), preferredTimescale: 60000).convertScale(timescale, method: method)
    }

    /// 速度を反映した出力上の長さ(timescale 600)
    private static func scaledDuration(_ duration: CMTime, speed: Double) -> CMTime {
        if abs(speed - 1) < 0.0001 {
            return duration.convertScale(timescale, method: .roundHalfAwayFromZero)
        }
        let seconds = duration.seconds / speed
        guard seconds.isFinite, seconds > 0 else { return .zero }
        return CMTime(seconds: seconds, preferredTimescale: timescale)
    }

    /// トラック末尾(無効なら 0)
    private static func trackEnd(_ track: AVMutableCompositionTrack) -> CMTime {
        let end = track.timeRange.end
        return (end.isValid && end.isNumeric) ? end : .zero
    }

    /// トラック末尾が time より前なら空区間を挿入して揃える
    private static func compositionPad(_ track: AVMutableCompositionTrack, to time: CMTime) {
        let currentEnd = trackEnd(track)
        if currentEnd < time {
            track.insertEmptyTimeRange(CMTimeRange(start: currentEnd, end: time))
        }
    }

    /// 出力時刻 t を含むコマの頭(1/fps の格子に切り下げる)
    private static func frameStart(_ t: Double, fps: Double) -> Double {
        guard fps > 0, t.isFinite else { return t }
        return (t * fps + 1e-6).rounded(.down) / fps
    }

    /// 元素材上の範囲 [sourceStart, sourceEnd) をアングル番号ごとの区間に分割する
    private static func compositionAngleRuns(multicam: MulticamInfo,
                                             sourceStart: Double,
                                             sourceEnd: Double) -> [(start: Double, end: Double, angle: Int)] {
        var runs: [(start: Double, end: Double, angle: Int)] = []
        var current = multicam.angleIndex(at: sourceStart)
        var runStart = sourceStart
        let sorted = multicam.switches.sorted { $0.time < $1.time }
        for sw in sorted where sw.time > sourceStart && sw.time < sourceEnd {
            let angle = min(max(sw.angle, 0), multicam.angles.count)
            if angle != current {
                if sw.time - runStart > 0.001 {
                    runs.append((start: runStart, end: sw.time, angle: current))
                }
                runStart = sw.time
                current = angle
            }
        }
        if sourceEnd - runStart > 0.001 {
            runs.append((start: runStart, end: sourceEnd, angle: current))
        }
        return runs
    }

    /// メインのクリップの素材(映像トラックと、その範囲・向き)を読む。読めなければ nil
    private static func loadVideoSource(_ url: URL) async -> CompositionAngleSource? {
        let asset = AVURLAsset(url: url)
        guard let track = (try? await asset.loadTracks(withMediaType: .video))?.first,
              let loaded = try? await track.load(.timeRange, .preferredTransform) else { return nil }
        return CompositionAngleSource(asset: asset, track: track, timeRange: loaded.0, transform: loaded.1)
    }

    /// 音声トラックとその範囲を読む。読めなければ nil
    private static func loadAudioSource(_ asset: AVAsset) async -> CompositionAudioSource? {
        guard let track = (try? await asset.loadTracks(withMediaType: .audio))?.first,
              let range = try? await track.load(.timeRange) else { return nil }
        return CompositionAudioSource(asset: asset, track: track, timeRange: range)
    }

    private static func loadAngleSource(_ angle: CameraAngle) async -> CompositionAngleSource? {
        let asset = AVURLAsset(url: angle.url)
        guard let track = (try? await asset.loadTracks(withMediaType: .video))?.first else { return nil }
        do {
            let (range, transform) = try await track.load(.timeRange, .preferredTransform)
            return CompositionAngleSource(asset: asset, track: track, timeRange: range, transform: transform)
        } catch {
            return nil
        }
    }
}

/// 読み込み済みアングル素材(黒のダミー映像にも使う)
struct CompositionAngleSource {
    /// track の持ち主。AVAssetTrack は asset を弱くしか持たないので、ここで持たないと挿入前に解放され、
    /// insertTimeRange が失敗してアングルの区間が黙ってメインの映像になっていた
    let asset: AVAsset
    let track: AVAssetTrack
    let timeRange: CMTimeRange
    let transform: CGAffineTransform
}

/// 読み込み済みの音声素材(1 回の合成の中で、同じファイルを使い回す)
struct CompositionAudioSource {
    /// track の持ち主(AVAssetTrack は asset を弱くしか持たないので、挿入が終わるまでここで持つ)
    let asset: AVAsset
    let track: AVAssetTrack
    let timeRange: CMTimeRange
}

// MARK: - 黒のダミー映像(Caches に 1 回だけ生成)

/// 静止画クリップや読めないクリップのために、コンポジションの長さを確保する小さな黒い mp4。
/// フレームは描画に使わない(コンポジタが画像または黒を描く)。
enum CompositionPlaceholder {

    static let pixelSize = 64
    private static let lock = NSLock()
    private static var cachedURL: URL?

    private static var fileURL: URL? {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let dir = caches.appendingPathComponent("VideoMania", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir.appendingPathComponent("placeholder_black_64_v1.mp4")
    }

    /// 黒のダミー映像(1 秒、64×64)。無ければ生成する。失敗したら nil
    static func blackVideoURL() async -> URL? {
        lock.lock()
        let cached = cachedURL
        lock.unlock()
        if let cached, FileManager.default.fileExists(atPath: cached.path) { return cached }

        guard let url = fileURL else { return nil }
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            remember(url)
            return url
        }
        let temp = url.deletingLastPathComponent().appendingPathComponent("placeholder_\(UUID().uuidString).mp4")
        let ok = await writeBlackVideo(to: temp)
        guard ok else {
            try? fm.removeItem(at: temp)
            return nil
        }
        if fm.fileExists(atPath: url.path) {
            try? fm.removeItem(at: temp)
        } else {
            do {
                try fm.moveItem(at: temp, to: url)
            } catch {
                try? fm.removeItem(at: temp)
                if !fm.fileExists(atPath: url.path) { return nil }
            }
        }
        remember(url)
        return url
    }

    /// 壊れていたファイルを捨てる(次回作り直す)
    static func discard(_ url: URL) {
        lock.lock()
        if cachedURL == url { cachedURL = nil }
        lock.unlock()
        try? FileManager.default.removeItem(at: url)
    }

    private static func remember(_ url: URL) {
        lock.lock()
        cachedURL = url
        lock.unlock()
    }

    private static func writeBlackVideo(to url: URL) async -> Bool {
        let size = pixelSize
        guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mp4) else { return false }
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: size,
            AVVideoHeightKey: size
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: size,
            kCVPixelBufferHeightKey as String: size
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input,
                                                           sourcePixelBufferAttributes: attributes)
        guard writer.canAdd(input) else { return false }
        writer.add(input)
        guard writer.startWriting() else { return false }
        writer.startSession(atSourceTime: .zero)

        var created: CVPixelBuffer? = nil
        if let pool = adaptor.pixelBufferPool {
            _ = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &created)
        }
        if created == nil {
            _ = CVPixelBufferCreate(kCFAllocatorDefault, size, size, kCVPixelFormatType_32BGRA,
                                    attributes as CFDictionary, &created)
        }
        guard let pixelBuffer = created else {
            writer.cancelWriting()
            return false
        }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        if let base = CVPixelBufferGetBaseAddress(pixelBuffer) {
            let total = CVPixelBufferGetBytesPerRow(pixelBuffer) * CVPixelBufferGetHeight(pixelBuffer)
            memset(base, 0, total)
            // BGRA のアルファを不透明に
            let bytes = base.assumingMemoryBound(to: UInt8.self)
            var i = 3
            while i < total {
                bytes[i] = 255
                i += 4
            }
        }
        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])

        let frameCount = 10
        var written = 0
        for index in 0..<frameCount {
            var waited = 0
            while !input.isReadyForMoreMediaData && waited < 200 {
                try? await Task.sleep(nanoseconds: 5_000_000)
                waited += 1
            }
            guard input.isReadyForMoreMediaData else { break }
            let time = CMTime(value: CMTimeValue(index), timescale: 10)
            if !adaptor.append(pixelBuffer, withPresentationTime: time) { break }
            written += 1
        }
        // 途中でやめたときは待たずに進むので、短いまま残ることがある
        guard writer.status == .writing, written == frameCount else {
            writer.cancelWriting()
            return false
        }
        input.markAsFinished()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writer.finishWriting {
                continuation.resume()
            }
        }
        return writer.status == .completed
    }
}

/// 偶数の整数に丸める(最小 2)
private func compositionEven(_ value: CGFloat) -> CGFloat {
    guard value.isFinite else { return 2 }
    let v = Int((value / 2).rounded()) * 2
    return CGFloat(max(2, v))
}
