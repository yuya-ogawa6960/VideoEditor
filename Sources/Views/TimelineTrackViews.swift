import SwiftUI
import UIKit
import QuartzCore

// =====================================================================
// タイムラインの部品(寸法・状態・各トラックの見た目)
// =====================================================================

enum TimelineMetrics {
    static let topPadding: CGFloat = 6
    static let bottomPadding: CGFloat = 6
    static let trackSpacing: CGFloat = 6
    /// 目盛り(上段にマーカーの旗、下段に時刻)
    static let rulerHeight: CGFloat = 26
    /// 重ね合わせ(Bロール / ワイプ / 写真)トラック
    static let overlayHeight: CGFloat = 32
    /// マルチカメラのカメラのトラック(V2・V3 …)の 1 段
    static let cameraHeight: CGFloat = 26
    static let videoHeight: CGFloat = 58
    /// 映像クリップの直下に出す J カット / L カットの音声バー用レーン
    static let splitAudioLaneHeight: CGFloat = 4
    /// クリップのサムネイルの下部に重ねる、音の大きさの波形の高さ(別の段は作らず、プレビューを広く保つ)
    static let audioWaveOverlayHeight: CGFloat = 20
    /// テキスト・ステッカートラック
    static let textHeight: CGFloat = 32
    /// 手書きトラック
    static let drawingHeight: CGFloat = 24
    static let subtitleHeight: CGFloat = 32
    static let audioHeight: CGFloat = 32
    /// ナレーショントラック
    static let narrationHeight: CGFloat = 32
    /// 全トラックを並べたときの高さ
    /// (目盛り + 重ね合わせ + 映像 + テキスト + 手書き + 字幕 + BGM + ナレーション = 8 トラック、すき間 7 つ)
    static let totalHeight: CGFloat = topPadding + rulerHeight + overlayHeight + videoHeight + splitAudioLaneHeight
        + textHeight + drawingHeight + subtitleHeight + audioHeight + narrationHeight
        + trackSpacing * 7 + bottomPadding

    /// サムネイル 1 枚の幅(正方形)
    static let tileWidth: CGFloat = 58
    /// クリップ間のすき間
    static let clipGap: CGFloat = 2
    static let handleWidth: CGFloat = 16
    static let subtitleHandleWidth: CGFloat = 12
    /// 画面外でも描画しておく余白
    static let cullMargin: CGFloat = 80
    /// 重なった重ね合わせを 1 段ずらす量(pt)
    static let overlayStackInset: CGFloat = 5
    /// 重ね合わせのずらし段数の上限
    static let overlayMaxStackDepth: Int = 3
    /// クリップ間のトランジションのバッジ(円)の直径
    static let transitionBadgeSize: CGFloat = 20
    /// トランジションの無い切れ目に出す小さなボタンの大きさ
    static let transitionAddSize: CGFloat = 16
    /// 切れ目のボタンを指で押せる幅・高さ(隣のクリップが細いときは狭める)
    static let transitionHitSize: CGFloat = 44
    /// マーカーの旗の高さ・旗竿の太さ・名前の最大幅
    static let markerFlagHeight: CGFloat = 12
    static let markerPoleWidth: CGFloat = 2
    static let markerLabelMaxWidth: CGFloat = 90
    /// マーカーをタップで拾う許容距離(pt)
    static let markerTapTolerance: CGFloat = 12

    /// トリムハンドルの見た目の幅と、指で掴める幅(外側へ広げる)
    static let handleVisualWidth: CGFloat = 14
    static let handleHitWidth: CGFloat = 44
    /// 選択枠の上下の帯の太さ
    static let selectionBarThickness: CGFloat = 3
    /// スナップする距離(pt)
    static let snapThreshold: CGFloat = 8
    /// 選択中の部品を動かし始めるまでのドラッグ量(pt)。触れただけ・縦のドラッグでは動かさない
    static let editStartDistance: CGFloat = 6
    /// 並べ替え中、持ち上げたクリップがこの幅まで画面の端に近づいたら自動でスクロールする(pt)と、その最高速(pt/秒)。
    /// クリップのトリム中(指が端に近づいたとき)も同じ値を使う
    static let reorderScrollMargin: CGFloat = 44
    static let reorderScrollPointsPerSecond: Double = 360
    /// 並べ替えの長押し(0.35 秒)のあいだに指が動いてもよい距離(pt)。これより動いた指はスクロールとして扱う
    static let reorderPressSlop: CGFloat = 14
    /// 並べ替え中のクリップを V2 へ持ち上げるのに要る、上向きのドラッグ量(pt)。縦の動きが横より大きいときだけ数える
    static let clipLiftDistance: CGFloat = 32
    /// 持ち上げの判定で、横の動きが主だとみなして基準を取り直すまでの遊び(pt)
    static let clipLiftSideSlop: CGFloat = 12
    /// 空のトラックをまとめた「+ 追加」行の高さ
    static let addRowHeight: CGFloat = 32
    /// 左端のトラックアイコンの大きさ
    static let trackChipSize: CGFloat = 24
    /// これより行が多いときは縦にスクロールする(映像 + 中身のあるトラック + 追加行)
    static let maxVisibleRows: Int = 5
    /// 最後のクリップの後ろの「+」タイルの幅
    static let addTileWidth: CGFloat = 44
    static var snapGuideColor: Color { VM.Track.snapGuide }

    /// 映像トラック(J/L カットのレーン込み)の高さ
    static var videoRowHeight: CGFloat { videoHeight + splitAudioLaneHeight }

    /// 表示するトラック行(中身のあるトラックだけ + 映像 + 追加行)
    static func visibleTracks(overlayLanes: Int, textLanes: Int, hasDrawings: Bool,
                              hasSubtitles: Bool, hasBGM: Bool, narrationLanes: Int,
                              mosaicLanes: Int, effectLanes: Int = 0, cameraLanes: Int = 0,
                              linkedAudioTracks: Int = 0, hasTelops: Bool = false) -> [TimelineTrackKind] {
        var rows: [TimelineTrackKind] = []
        // 映像のトラックは業務用ソフトと同じく V1 の上へ積み重ねる(上の行ほど上に重なって映る):
        // テキスト・ステッカー(いちばん上)→ 手書き → オーバーレイ → モザイク(FX)→ V1
        // モザイクは V1 の映像だけにかかる(オーバーレイより先に描く)ので、V1 の直上に置く
        if textLanes > 0 { rows.append(.text(lanes: textLanes)) }
        if hasDrawings { rows.append(.drawing) }
        // 名前テロップは手書き・テキストの下、映像エフェクトの上に描かれる(DocumentaryRenderer.applyOverlays)
        if hasTelops { rows.append(.telop) }
        // 映像エフェクトはオーバーレイまでを合わせた画面にかかる(テキスト・手書きにはかからない)ので、オーバーレイの上
        if effectLanes > 0 { rows.append(.effect(lanes: effectLanes)) }
        if overlayLanes > 0 { rows.append(.overlay(lanes: overlayLanes)) }
        if mosaicLanes > 0 { rows.append(.mosaic(lanes: mosaicLanes)) }
        // マルチカメラのアングルは V1 のクリップの中で描かれる(モザイクもかかる)ので、モザイクの下・V1 の直上
        if cameraLanes > 0 { rows.append(.camera(lanes: cameraLanes)) }
        rows.append(.video)
        // 映像の音声の段(A1 = V1、A2 = V2 …)は業務用ソフトと同じく V1 の直下へ並べる
        if linkedAudioTracks > 0 { rows.append(.linkedAudio(tracks: linkedAudioTracks)) }
        if hasSubtitles { rows.append(.subtitle) }
        if hasBGM { rows.append(.audio) }
        if narrationLanes > 0 { rows.append(.narration(lanes: narrationLanes)) }
        rows.append(.add)
        return rows
    }

    static func visibleTracks(for snapshot: ProjectSnapshot) -> [TimelineTrackKind] {
        visibleTracks(overlayLanes: overlayLaneCount(snapshot.overlays),
                      textLanes: textLaneCount(textOnlyClips(snapshot.textClips)),
                      hasDrawings: !snapshot.drawings.isEmpty,
                      hasSubtitles: !snapshot.subtitles.isEmpty,
                      hasBGM: snapshot.audio.bgmURL != nil,
                      narrationLanes: narrationLaneCount(snapshot.narration),
                      mosaicLanes: mosaicLaneCount(snapshot.textClips),
                      effectLanes: effectLaneCount(snapshot.videoEffects),
                      cameraLanes: cameraLaneCount(snapshot.clips),
                      linkedAudioTracks: linkedAudioTrackCount(clips: snapshot.clips, overlays: snapshot.overlays,
                                                               narration: snapshot.narration),
                      hasTelops: !snapshot.lowerThirds.isEmpty)
    }

    /// 音声の段(A1 = V1、A2 = V2 …)の数。映像とリンク中の音声と、リンクを解除した音声のいちばん大きい段まで
    static func linkedAudioTrackCount(clips: [Clip], overlays: [OverlayClip], narration: [NarrationClip]) -> Int {
        var count = clips.contains(where: { clipHasLinkedAudio($0) }) ? 1 : 0
        if overlays.contains(where: { overlayHasLinkedAudio($0) }) {
            let lanes = overlayLanes(overlays)
            for o in overlays where overlayHasLinkedAudio(o) {
                count = max(count, (lanes[o.id] ?? 0) + 2)
            }
        }
        for n in narration {
            if let track = n.track { count = max(count, track) }
        }
        return count
    }

    /// V1 のクリップの音声を A1 に出すか(音声があり、ミュートしていない動画)
    static func clipHasLinkedAudio(_ clip: Clip) -> Bool {
        !clip.isStill && clip.hasAudio && !clip.isMuted
    }

    /// オーバーレイの音声を A2 … に出すか(音量のある動画)
    static func overlayHasLinkedAudio(_ overlay: OverlayClip) -> Bool {
        !overlay.isImage && overlay.volume > 0.001
    }

    /// ナレーションの段に並べる音声(リンクを解除した音声は A1 … の段)
    static func narrationOnly(_ narration: [NarrationClip]) -> [NarrationClip] {
        narration.filter { $0.track == nil }
    }

    /// 映像とリンク中の音声のバー
    static var linkedAudioColor: Color { VM.Track.linkedAudio }

    /// カメラのトラックの段数(V1 のクリップの中で実際に区間のあるアングルの番号のいちばん大きいもの。
    /// 使っていないアングルの空の段は作らない。逆再生中のクリップは合成で使わないので数えない)
    static func cameraLaneCount(_ clips: [Clip]) -> Int {
        var count = 0
        for clip in clips where !clip.multicam.angles.isEmpty && !(clip.isReversed && clip.reversedURL != nil) {
            let multicam = clip.multicam
            // MulticamSwitcherPanel.runs と同じ範囲: クリップの頭で映っているカメラ + クリップの中の切替先
            var used = multicam.angleIndex(at: clip.startTime)
            for s in multicam.switches where s.time > clip.startTime && s.time < clip.endTime {
                used = max(used, min(max(s.angle, 0), multicam.angles.count))
            }
            count = max(count, used)
        }
        return count
    }

    /// 行を全部並べたときの高さ(行間込み)
    static func rowsHeight(_ rows: [TimelineTrackKind]) -> CGFloat {
        guard !rows.isEmpty else { return 0 }
        var sum: CGFloat = 0
        for row in rows {
            sum += row.height
        }
        let gaps = CGFloat(rows.count - 1) * trackSpacing
        return sum + gaps
    }

    /// 画面に見せる行の高さ(maxVisibleRows を超える分はスクロール)
    /// maxHeight: タイムライン全体の高さの上限(nil なら行数だけで決める)。段が多くて行が高いときも、
    /// これを超える分は縦にスクロールする(プレビューが潰れたり、ツールバーが画面の外へ出たりしないように)
    static func rowsViewportHeight(_ rows: [TimelineTrackKind], maxHeight: CGFloat? = nil) -> CGFloat {
        let byRows: CGFloat = rows.count <= maxVisibleRows
            ? rowsHeight(rows)
            : rowsHeight(Array(rows.prefix(maxVisibleRows)))
        guard let maxHeight else { return byRows }
        let top: CGFloat = topPadding + rulerHeight + trackSpacing
        // 上限が小さすぎても、映像の行ひとつ分は見せる
        let limit: CGFloat = max(videoRowHeight, maxHeight - top - bottomPadding)
        return min(byRows, limit)
    }

    /// タイムライン全体の高さ(目盛り + 見せる行 + 余白)
    static func height(for rows: [TimelineTrackKind], maxHeight: CGFloat? = nil) -> CGFloat {
        let top: CGFloat = topPadding + rulerHeight + trackSpacing
        return top + rowsViewportHeight(rows, maxHeight: maxHeight) + bottomPadding
    }

    static var background: Color { VM.Palette.background }
    static var subtitleColor: Color { VM.Track.caption }
    static var audioColor: Color { VM.Track.audio }
    static var overlayColor: Color { VM.Track.overlay }
    static var narrationColor: Color { VM.Track.narration }
    static var splitAudioColor: Color { VM.Track.splitAudio }
    /// テキスト・ステッカー(ティール)
    static var textColor: Color { VM.Track.text }
    /// 手書き
    static var drawingColor: Color { VM.Track.drawing }
    /// マーカー
    static let markerChapterColor = Color(red: 1.0, green: 0.58, blue: 0.16)
    static let markerNoteColor = Color(red: 1.0, green: 0.86, blue: 0.25)
    static var markerBeatColor: Color { VM.Palette.ink.opacity(0.45) }
    /// クリップ内の波形(控えめ)
    static let clipWaveformColor = Color.white.opacity(0.42)
    /// 音声バー(BGM・ナレーション)内の波形
    static var barWaveformColor: Color { VM.Track.onStrong.opacity(0.55) }

    static func markerColor(for kind: MarkerKind) -> Color {
        switch kind {
        case .chapter: return markerChapterColor
        case .note: return markerNoteColor
        case .beat: return markerBeatColor
        }
    }

    /// 画面内に見えている部分だけに切り詰めた範囲(見えなければ nil)
    static func visibleSpan(x: CGFloat, width: CGFloat, viewWidth: CGFloat) -> TimelineSpan? {
        guard x.isFinite, width.isFinite, width > 0 else { return nil }
        let left = max(x, -cullMargin)
        let right = min(x + width, viewWidth + cullMargin)
        guard right > left else { return nil }
        return TimelineSpan(x: left, width: right - left)
    }

    /// 端に貼り付くラベルの位置(見えている範囲内のローカル座標)
    static func stickyLabelX(trueX: CGFloat, visibleX: CGFloat, visibleWidth: CGFloat, labelWidth: CGFloat) -> CGFloat {
        let local = max(trueX, 0) - visibleX
        return min(max(0, local), max(0, visibleWidth - labelWidth))
    }

    /// テキストの段と段の間(pt)
    static let textLaneGap: CGFloat = 2

    /// 段のタップの判定を上下に広げる量。トラックの上端・下端の段は行間の半分まで(見た目 32pt + 3 + 3 = 38pt)、
    /// 同じトラックの段どうしは段の間の半分まで。隣のトラック・隣の段の判定とは重ねない。
    /// row は上から数えた段の番号、rows はそのトラックの段数
    static func laneHitInsets(row: Int, rows: Int) -> (top: CGFloat, bottom: CGFloat) {
        let n = max(1, rows)
        let top: CGFloat = row <= 0 ? trackSpacing / 2 : textLaneGap / 2
        let bottom: CGFloat = row >= n - 1 ? trackSpacing / 2 : textLaneGap / 2
        return (top, bottom)
    }

    /// 時間が重なる要素を別の段に振り分ける(開始が早い順に、空いている一番上の段へ)。
    /// spans は (id, 開始, 終了) を元の並び順で渡す(開始が同じなら元の順)
    static func lanes(_ spans: [(id: UUID, start: Double, end: Double)]) -> [UUID: Int] {
        let ordered = spans.enumerated().sorted { a, b in
            if a.element.start != b.element.start { return a.element.start < b.element.start }
            return a.offset < b.offset
        }
        var laneEnds: [Double] = []
        var result: [UUID: Int] = [:]
        for entry in ordered {
            let span = entry.element
            if let lane = laneEnds.firstIndex(where: { $0 <= span.start + 0.0005 }) {
                laneEnds[lane] = span.end
                result[span.id] = lane
            } else {
                laneEnds.append(span.end)
                result[span.id] = laneEnds.count - 1
            }
        }
        return result
    }

    static func laneCount(_ lanes: [UUID: Int]) -> Int {
        guard !lanes.isEmpty else { return 0 }
        return (lanes.values.max() ?? 0) + 1
    }

    /// 1 段の高さ h を lanes 段重ねた高さ
    static func stackedHeight(_ h: CGFloat, lanes: Int) -> CGFloat {
        let n = CGFloat(max(1, lanes))
        return h * n + textLaneGap * (n - 1)
    }

    static func textLanes(_ clips: [TextClip]) -> [UUID: Int] {
        lanes(clips.map { (id: $0.id, start: $0.start, end: $0.end) })
    }

    /// テキスト・ステッカーの行に出す部品(モザイクを除く)
    static func textOnlyClips(_ clips: [TextClip]) -> [TextClip] {
        clips.filter { !$0.isMosaic }
    }

    /// モザイク(FX)の行に出す部品
    static func mosaicClips(_ clips: [TextClip]) -> [TextClip] {
        clips.filter { $0.isMosaic }
    }

    /// モザイクの段(モザイクどうしの重なりだけで決める。テキストとは別の行)
    static func mosaicLanes(_ clips: [TextClip]) -> [UUID: Int] {
        textLanes(mosaicClips(clips))
    }

    /// オーバーレイの段。段を選んだもの(lane)を先に、その段か重ならない一つ上の段へ置き、残りは空いている一番下の段へ。
    /// 選んだ段は詰めない(空いた V2 の上の V3 へも置ける)。合成の重なり順(CompositionBuilder.sortedOverlaysByLane)もこれを使う
    static func overlayLanes(_ overlays: [OverlayClip]) -> [UUID: Int] {
        guard overlays.contains(where: { $0.lane != nil }) else {
            return lanes(overlays.map { (id: $0.id, start: $0.start, end: $0.end) })
        }
        let ordered = overlays.enumerated().sorted { a, b in
            let pa = a.element.lane != nil, pb = b.element.lane != nil
            if pa != pb { return pa }
            if a.element.start != b.element.start { return a.element.start < b.element.start }
            return a.offset < b.offset
        }
        var occupied: [[(start: Double, end: Double)]] = []
        var raw: [UUID: Int] = [:]
        for entry in ordered {
            let o = entry.element
            var lane = max(0, o.lane ?? 0)
            while lane < occupied.count,
                  occupied[lane].contains(where: { $0.start < o.end - 0.0005 && o.start < $0.end - 0.0005 }) {
                lane += 1
            }
            while occupied.count <= lane { occupied.append([]) }
            occupied[lane].append((start: o.start, end: o.end))
            raw[o.id] = lane
        }
        return raw
    }

    static func narrationLanes(_ narration: [NarrationClip]) -> [UUID: Int] {
        lanes(narrationOnly(narration).map { (id: $0.id, start: $0.start, end: $0.start + $0.duration) })
    }

    static func textLaneCount(_ clips: [TextClip]) -> Int { laneCount(textLanes(clips)) }
    static func mosaicLaneCount(_ clips: [TextClip]) -> Int { laneCount(mosaicLanes(clips)) }
    static func overlayLaneCount(_ overlays: [OverlayClip]) -> Int { laneCount(overlayLanes(overlays)) }
    static func narrationLaneCount(_ narration: [NarrationClip]) -> Int { laneCount(narrationLanes(narration)) }

    /// 映像エフェクトの段(時間が重なるものは別の段)
    static func effectLanes(_ effects: [VideoEffectClip]) -> [UUID: Int] {
        lanes(effects.map { (id: $0.id, start: $0.start, end: $0.end) })
    }
    static func effectLaneCount(_ effects: [VideoEffectClip]) -> Int { laneCount(effectLanes(effects)) }
    /// 映像エフェクトの 1 段の高さ
    static let effectHeight: CGFloat = 28
    /// 映像エフェクト(すみれ色)
    static var effectColor: Color { VM.Track.effect }

    /// 業務用ソフトと同じ呼び方の段の名前(V1 = メイン映像、上に重なるほど番号が大きい。A = 音声、ST = 字幕)。
    /// キーは TimelineTrackKind.key、値は段ごとの名前(上の段から)
    static func trackLabels(for rows: [TimelineTrackKind]) -> [String: [String]] {
        var result: [String: [String]] = [:]
        var nextV = 2
        var overlayLanes = 0
        var textLanes = 0
        var mosaicLanes = 0
        var hasDrawing = false
        var narrationLanes = 0
        var hasAudio = false
        var effectLanes = 0
        var cameraLanes = 0
        var linkedTracks = 0
        for row in rows {
            switch row {
            case .camera(let lanes): cameraLanes = lanes
            case .effect(let lanes): effectLanes = lanes
            case .overlay(let lanes): overlayLanes = lanes
            case .text(let lanes): textLanes = lanes
            case .mosaic(let lanes): mosaicLanes = lanes
            case .drawing: hasDrawing = true
            case .narration(let lanes): narrationLanes = lanes
            case .audio: hasAudio = true
            case .linkedAudio(let tracks): linkedTracks = tracks
            case .video, .subtitle, .add, .telop: break
            }
        }
        result["video"] = ["V1"]
        // 映像エフェクトも画面にかける効果なので V の番号には数えず「EF」(段が複数なら上から EF2, EF1 …)
        if effectLanes > 0 {
            result["effect"] = effectLanes == 1 ? ["EF"] : (0..<effectLanes).map { "EF\(effectLanes - $0)" }
        }
        // モザイクは V1 の映像にかける効果なので V の番号には数えず「FX」(段が複数なら上から FX2, FX1 …)
        if mosaicLanes > 0 {
            result["mosaic"] = mosaicLanes == 1 ? ["FX"] : (0..<mosaicLanes).map { "FX\(mosaicLanes - $0)" }
        }
        // 描画の重なり順(カメラ → オーバーレイ → 手書き → テキスト)に合わせて番号を振る。
        // 段は下(V1 に近い方)から番号が増え、名前の並びは上の段から(段 0 がいちばん下)
        // カメラのトラックはアングル 1 = V2、アングル 2 = V3 …
        if cameraLanes > 0 {
            let base = nextV
            result["camera"] = (0..<cameraLanes).map { "V\(base + cameraLanes - 1 - $0)" }
            nextV += cameraLanes
        }
        if overlayLanes > 0 {
            let base = nextV
            result["overlay"] = (0..<overlayLanes).map { "V\(base + overlayLanes - 1 - $0)" }
            nextV += overlayLanes
        }
        if hasDrawing {
            result["drawing"] = ["V\(nextV)"]
            nextV += 1
        }
        if textLanes > 0 {
            let base = nextV
            result["text"] = (0..<textLanes).map { "V\(base + textLanes - 1 - $0)" }
            nextV += textLanes
        }
        result["subtitle"] = ["ST1"]
        // 映像の音声の段は対応する V と同じ番号(A1 = V1。オーバーレイの段 k は V の番号と同じ)。BGM・ナレーションはその後ろ
        var nextA = 1
        if linkedTracks > 0 {
            let overlayBase = 2 + cameraLanes
            let names: [String] = (1...linkedTracks).map { track in
                track == 1 ? "A1" : "A\(overlayBase + track - 2)"
            }
            result["linkedAudio"] = names
            nextA = (linkedTracks == 1 ? 1 : overlayBase + linkedTracks - 2) + 1
        }
        if hasAudio {
            result["audio"] = ["A\(nextA)"]
            nextA += 1
        }
        if narrationLanes > 0 {
            result["narration"] = (0..<narrationLanes).map { "A\(nextA + $0)" }
        }
        return result
    }

    /// 段数に応じたテキストトラックの高さ
    static func textTrackHeight(lanes: Int) -> CGFloat {
        stackedHeight(textHeight, lanes: lanes)
    }

    /// 重なりの深さに応じた上側のずらし量
    static func overlayInset(depth: Int) -> CGFloat {
        CGFloat(min(max(depth, 0), overlayMaxStackDepth)) * overlayStackInset
    }
}

struct TimelineSpan {
    let x: CGFloat
    let width: CGFloat
}

/// タイムラインのトラック行の種類(目盛りは別扱い)
enum TimelineTrackKind: Hashable {
    case video, drawing, subtitle, audio, add
    /// 名前テロップ(LowerThird)。バーをタップすると編集のパネルが開く(動かす・長さを変えるのはパネルで)。
    /// 1.12.116 で追加(それまでタイムラインに出ず、あとから選び直せなかった)
    case telop
    /// マルチカメラのカメラのトラック(アングル 1 = V2 …)。V1 のクリップの中の切替から描く
    case camera(lanes: Int)
    /// 重なる分だけ段を増やすトラック
    case overlay(lanes: Int)
    /// テキスト・ステッカー(モザイクは除く)
    case text(lanes: Int)
    /// モザイク・ぼかし(FX)。TextClip の isMosaic だけを V1 の直上に並べる(見た目・高さはテキスト行と同じ)
    case mosaic(lanes: Int)
    case narration(lanes: Int)
    /// 映像エフェクト(VideoEffectClip。重なる分だけ段を増やす)
    case effect(lanes: Int)
    /// 映像の音声(A1 = V1、A2 = V2 …)。リンク中の音声と、リンクを解除した音声を並べる
    case linkedAudio(tracks: Int)

    /// 行の見分け(段数が変わっても同じ行として扱う)
    var key: String {
        switch self {
        case .camera: return "camera"
        case .effect: return "effect"
        case .overlay: return "overlay"
        case .video: return "video"
        case .text: return "text"
        case .mosaic: return "mosaic"
        case .drawing: return "drawing"
        case .telop: return "telop"
        case .subtitle: return "subtitle"
        case .audio: return "audio"
        case .narration: return "narration"
        case .linkedAudio: return "linkedAudio"
        case .add: return "add"
        }
    }

    var height: CGFloat {
        switch self {
        case .camera(let lanes): return TimelineMetrics.stackedHeight(TimelineMetrics.cameraHeight, lanes: lanes)
        case .effect(let lanes): return TimelineMetrics.stackedHeight(TimelineMetrics.effectHeight, lanes: lanes)
        case .overlay(let lanes): return TimelineMetrics.stackedHeight(TimelineMetrics.overlayHeight, lanes: lanes)
        case .video: return TimelineMetrics.videoRowHeight
        case .text(let lanes): return TimelineMetrics.textTrackHeight(lanes: lanes)
        case .mosaic(let lanes): return TimelineMetrics.textTrackHeight(lanes: lanes)
        case .drawing: return TimelineMetrics.drawingHeight
        case .telop: return TimelineMetrics.drawingHeight
        case .subtitle: return TimelineMetrics.subtitleHeight
        case .audio: return TimelineMetrics.audioHeight
        case .narration(let lanes): return TimelineMetrics.stackedHeight(TimelineMetrics.narrationHeight, lanes: lanes)
        case .linkedAudio(let tracks): return TimelineMetrics.stackedHeight(TimelineMetrics.narrationHeight, lanes: tracks)
        case .add: return TimelineMetrics.addRowHeight
        }
    }

    /// 左端に出すアイコン(追加行は無し)
    var iconName: String? {
        switch self {
        case .camera: return "camera.on.rectangle"
        case .effect: return "camera.filters"
        case .overlay: return "photo.on.rectangle"
        case .video: return "film"
        case .text: return "textformat"
        case .mosaic: return "checkerboard.rectangle"
        case .drawing: return "scribble"
        case .telop: return "person.text.rectangle"
        case .subtitle: return "captions.bubble"
        case .audio: return "music.note"
        case .narration: return "mic.fill"
        case .linkedAudio: return "waveform"
        case .add: return nil
        }
    }
}

/// カメラのトラックに描く区間(V1 のクリップの中の切替から作る)
struct TimelineCameraSegment: Identifiable {
    let id: String
    let clipID: UUID
    /// アングルの番号(1 から。1 = V2)
    let angle: Int
    let angleCount: Int
    /// この切替の区間(メインの元素材の秒)。メニューで変えるときはこの範囲ごと変える
    let runStart: Double
    let runEnd: Double
    /// false = アングルの映像が無い所(合成もスイッチャーも V1 を映す)
    let hasFootage: Bool
    let visibleX: CGFloat
    let visibleWidth: CGFloat
    /// 区間の始まりの作品の秒(スイッチャーを開く位置)
    let timelineStart: Double
}

/// カメラのトラックの区間のバー(スイッチャーと同じ色)
struct TimelineCameraBar: View {
    let angle: Int
    let hasFootage: Bool
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(MulticamSwitcherPanel.color(angle).opacity(hasFootage ? 0.85 : 0.3))
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .strokeBorder(VM.Palette.ink.opacity(hasFootage ? 0.25 : 0.5),
                              style: StrokeStyle(lineWidth: 1, dash: hasFootage ? [] : [3, 3]))
            if width >= 44 {
                Text(hasFootage ? String(localized: "アングル\(angle)") : String(localized: "映像なし"))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(hasFootage ? Color.white : VM.Palette.ink)
                    .lineLimit(1)
                    .padding(.horizontal, 6)
            }
        }
        .frame(width: max(width, 1), height: height, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// 出力タイムライン上のクリップの範囲(トランジションの重なりを反映した秒)
struct TimelineClipRange {
    let start: Double
    let end: Double
    var duration: Double { max(0, end - start) }
}

/// 1 回の描画で使う値のまとめ(body で監視対象を読んでから GeometryReader の中へ渡す)
struct TimelineFrameData {
    /// 表示する時刻(スクラブ中はその値)
    let time: Double
    let pps: CGFloat
    /// トランジションの重なりを反映した全体の長さ
    let total: Double
    /// オーバーレイやナレーションを含めない V1 の終端
    let mainEnd: Double
    /// project.clips と同じ順のクリップ範囲
    let ranges: [TimelineClipRange]
    let snapshot: ProjectSnapshot
}

/// 部品のドラッグ中に固定しておく行と段の割り当て(動かすたびに段が変わってバーが行を飛んだり、行の高さが変わったりしない)
struct TimelineFrozenLanes {
    let rows: [TimelineTrackKind]
    /// テキスト・ステッカー(モザイク以外)の段
    let textLanes: [UUID: Int]
    /// モザイク(FX 行)の段
    let mosaicLanes: [UUID: Int]
    let overlayLanes: [UUID: Int]
    let narrationLanes: [UUID: Int]
    /// 映像エフェクトの段
    var effectLanes: [UUID: Int] = [:]
}

/// 段を移すドラッグ中に出す、離したときの置き場所の印(位置はトラック行の座標。縦スクロール前)
struct TimelineCarrySlot: Equatable {
    /// V1 へ入れる(切れ目に縦線を出す)
    var isMain: Bool
    /// 印の上端の y
    var y: CGFloat
    /// 置く時刻(秒。V1 は切れ目の時刻)と長さ(秒)
    var start: Double
    var duration: Double
    /// 段の名前(V2・V3 …)
    var label: String = ""
    /// V1 から持ち上げたクリップの影(サムネイル)を印の中に出す
    var showsGhost: Bool = false
    var thumbnail: UIImage? = nil
}

/// 再描画を伴わないジェスチャー管理用の状態
final class TimelineInteraction {
    var scrollStartTime: Double? = nil
    var scrollStartTranslation: CGFloat = 0
    var scrollBlocked: Bool = false
    var lastSeekTime: CFTimeInterval = 0
    var pinchStartPPS: Double? = nil
    var edit: TimelineEditKind? = nil
    /// 選択中の部品に触れていて、editStartDistance だけ動くまで編集を始めるのを待っている
    var editPending: Bool = false
    /// この指では編集しない(縦方向に動いた、ピンチで取り消した)
    var editDeclined: Bool = false
    /// 待っている編集が縦のドラッグも受け付ける(オーバーレイの段の移動)。縦スクロールに渡さない
    var editAllowsVertical: Bool = false
    /// オーバーレイを動かし始めたときの段の割り当て(縦のドラッグで段を変えるときの基準)
    var editStartOverlayLanes: [UUID: Int]? = nil
    /// 離したら、動かしているオーバーレイを V1 に入れる(V2 より下へ下ろした)
    var overlayToMain: Bool = false
    /// 離したら、並べ替え中のクリップを V2 へ持ち上げる(V1 より上へ上げた)
    var clipToOverlay: Bool = false
    /// 段を移すドラッグで、離したときに置く段(0 = V2。nil なら段は変えない)
    var carryLane: Int? = nil
    /// V1 から持ち上げたクリップを置く時刻(秒)
    var carryStart: Double? = nil
    /// 持ち上げたときに指があった位置の、クリップの頭からの秒(影を指に付けて動かす)
    var carryGrabOffset: Double = 0
    /// 並べ替えを始めたときの再生位置(端の自動スクロールで動いても、押した位置の時刻を出せるように)
    var carryPressTime: Double = 0
    /// この編集で履歴を取ったか(最初に実際に値が変わるときに 1 回だけ取る)
    var historyRecorded: Bool = false
    /// V1 の編集(トリム・並べ替え)を始める前のクリップの配置(終わったら部品を付いて動かす)
    var clipLayout: ClipLayoutSnapshot? = nil
    /// 並べ替えを始める前のクリップの並び(ピンチで取り消すときに戻す)
    var editStartClips: [Clip]? = nil
    /// 並べ替え中・クリップのトリム中・部品の移動や長さ変更中の端の自動スクロールの速さ(-1 ... 1。0 で止まる)
    var reorderScrollFactor: CGFloat = 0
    /// クリップのトリム中・部品の移動や長さ変更中に端の自動スクロールで流れた量(pt)。
    /// 指の移動量に足して、端(部品)を指に付けたままにする
    var trimScrollPoints: CGFloat = 0
    /// クリップのトリム中・部品の移動や長さ変更中の指の最新の移動量(pt)。
    /// 指を止めたまま自動スクロールしている間もトリム・移動を進めるため
    var trimTranslation: CGFloat = 0
    /// オーバーレイを動かしている指の最新のドラッグ(自動スクロールで流れている間も、置き場所の印を出し直すため)
    var carryDrag: DragGesture.Value? = nil
    /// スクロールのドラッグの指の最新の移動量(触れた位置から)。長押し中に指がどれだけずれたかを見る
    var scrollTranslation: CGSize = .zero
    /// 並べ替え中のクリップを V2 へ持ち上げる判定の基準にする指の位置(ドラッグの移動量)。
    /// 下へ動いたとき・横の動きが主のときに取り直す。nil ならまだ決めていない
    var liftReference: CGSize? = nil
    /// 編集中にスナップする候補の時刻(編集開始時に 1 回だけ集める)
    var snapTargets: [Double] = []
    /// 今スナップしている時刻(同じ候補で何度も振動させないため)
    var lastSnapTarget: Double? = nil
    /// トリムが限界に達しているか(達した瞬間に 1 回だけ振動させるため)
    var atTrimLimit: Bool = false
    /// スクロールのドラッグが縦方向(トラックの縦スクロール)か。nil ならまだ決めていない
    var verticalScroll: Bool? = nil
    var verticalStartOffset: CGFloat = 0
    var verticalMaxOffset: CGFloat = 0
    var verticalStartTranslation: CGFloat = 0
    /// クリップのトリム開始時の、動かす端のタイムライン上の時刻(スナップ用)
    var trimEdgeTime: Double = 0
    /// 編集開始直後の最初のスナップでは振動させない(隣の端に最初から揃っている場合)
    var snapPrimed: Bool = false
}

enum TimelineEditKind {
    case trimClip(id: UUID, leading: Bool, originalStart: Double, originalEnd: Double)
    case trimSubtitle(id: UUID, leading: Bool, originalStart: Double, originalEnd: Double)
    case moveSubtitle(id: UUID, originalStart: Double, originalEnd: Double)
    case reorder(id: UUID)
    case moveOverlay(id: UUID, originalStart: Double)
    case trimOverlay(id: UUID, leading: Bool, original: OverlayClip)
    case moveNarration(id: UUID, originalStart: Double)
    case trimNarration(id: UUID, leading: Bool, original: NarrationClip)
    case moveText(id: UUID, originalStart: Double)
    case trimText(id: UUID, leading: Bool, original: TextClip)
    case moveDrawing(id: UUID, originalStart: Double)
    case trimDrawing(id: UUID, leading: Bool, original: DrawingClip)
    case moveMarker(id: UUID, originalTime: Double)
    case moveEffect(id: UUID, originalStart: Double)
    case trimEffect(id: UUID, leading: Bool, original: VideoEffectClip)
    /// BGM を流す範囲(タイムライン上の秒)を、長さを変えずに動かす / 端を動かす
    case moveBGM(originalStart: Double, originalEnd: Double)
    case trimBGM(leading: Bool, originalStart: Double, originalEnd: Double)

    /// 部品(テキスト・字幕・オーバーレイ・音・BGM の範囲・手書き・映像エフェクト・マーカー)の移動・長さ変更か。
    /// V1 のクリップのトリム・並べ替えは端の自動スクロールの動きが違うので、これで分ける
    var isItemEdit: Bool {
        switch self {
        case .trimClip, .reorder:
            return false
        default:
            return true
        }
    }
}

/// 映像トラック上の 1 クリップの配置
struct TimelineClipItem: Identifiable {
    let id: UUID
    let clip: Clip
    /// 実際の左端(画面座標)
    let screenX: CGFloat
    /// 実際の幅
    let width: CGFloat
    /// 画面内に見えている範囲
    let visibleX: CGFloat
    let visibleWidth: CGFloat
    let isLifted: Bool
}

/// クリップ間の切れ目の配置(id はトランジションを持つ前側のクリップ)。
/// isActive が false の切れ目には、トランジションを付ける小さなボタンを出す
struct TimelineTransitionItem: Identifiable {
    let id: UUID
    let centerX: CGFloat
    /// 重なり(トランジションがかかっている範囲)の始まりと終わり
    let startX: CGFloat
    let endX: CGFloat
    let seconds: Double
    let type: TransitionType
    var isActive: Bool = true
    /// 指で押せる幅(前後のクリップが細いときは、クリップのタップを残すため狭める)
    var hitWidth: CGFloat = TimelineMetrics.transitionBadgeSize
    /// 後ろ側のクリップ
    var nextID: UUID? = nil
}

/// 段のタップの判定を上下に広げる形(見た目の高さは変えない)
struct TimelineHitShape: Shape {
    var top: CGFloat
    var bottom: CGFloat

    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX, y: rect.minY - top, width: rect.width, height: rect.height + top + bottom))
    }
}

extension View {
    /// 段のタップの判定を上下に広げる(TimelineMetrics.laneHitInsets)
    func timelineLaneHitArea(row: Int, rows: Int) -> some View {
        let insets = TimelineMetrics.laneHitInsets(row: row, rows: rows)
        return contentShape(TimelineHitShape(top: insets.top, bottom: insets.bottom))
    }
}

/// 字幕など、幅を持つ要素の配置
struct TimelineSpanItem: Identifiable {
    let id: UUID
    let text: String
    let screenX: CGFloat
    let width: CGFloat
    let visibleX: CGFloat
    let visibleWidth: CGFloat
    let labelX: CGFloat
    /// 長さ(秒)
    var duration: Double = 0
    /// 要確認の字幕(赤く出す)
    var isFlagged: Bool = false
}

/// 重ね合わせトラック上の 1 要素の配置
struct TimelineOverlayItem: Identifiable {
    let id: UUID
    let overlay: OverlayClip
    let screenX: CGFloat
    let width: CGFloat
    let visibleX: CGFloat
    let visibleWidth: CGFloat
    let labelX: CGFloat
    /// 重なりの深さ(0 = 一番上のレーン)
    let depth: Int
}

/// ナレーショントラック上の 1 要素の配置
struct TimelineNarrationItem: Identifiable {
    let id: UUID
    let clip: NarrationClip
    let screenX: CGFloat
    let width: CGFloat
    let visibleX: CGFloat
    let visibleWidth: CGFloat
    let labelX: CGFloat
}

/// A の段に描く、映像とリンク中の音声の 1 本(V1 のクリップ・オーバーレイの位置そのまま)
struct TimelineLinkedAudioItem: Identifiable {
    /// クリップ・オーバーレイの id
    let id: UUID
    /// 描画用(名前・音声ファイル・ファイル上の開始秒)
    let clip: NarrationClip
    /// 上から数えた段(0 = A1)
    let lane: Int
    let screenX: CGFloat
    let visibleX: CGFloat
    let visibleWidth: CGFloat
    let labelX: CGFloat
    /// タップで選ぶ映像の部品
    let target: EditorSelection
    let showsWaveform: Bool
}

/// テキスト・ステッカートラック上の 1 要素の配置
struct TimelineTextItem: Identifiable {
    let id: UUID
    let textClip: TextClip
    let screenX: CGFloat
    let width: CGFloat
    let visibleX: CGFloat
    let visibleWidth: CGFloat
    let labelX: CGFloat
}

/// 手書きトラック上の 1 要素の配置
struct TimelineDrawingItem: Identifiable {
    let id: UUID
    let drawing: DrawingClip
    let screenX: CGFloat
    let width: CGFloat
    let visibleX: CGFloat
    let visibleWidth: CGFloat
    let labelX: CGFloat
}

/// 目盛り上のマーカー(メモ・チャプター)の配置
struct TimelineMarkerItem: Identifiable {
    let id: UUID
    let marker: TimelineMarker
    /// マーカーの時刻の画面 x 座標
    let screenX: CGFloat
}

enum TimelineFormat {
    /// 0:05 / 1:30 / 1:02:03
    static func label(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0:00" }
        let total = Int(max(0, seconds).rounded())
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }

    /// 0:05.2 / 1:30.0(10 分の 1 秒まで)
    static func precise(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0:00.0" }
        let tenths = Int((max(0, seconds) * 10).rounded(.down))
        let totalSeconds = tenths / 10
        let fraction = tenths % 10
        let m = totalSeconds / 60
        let s = totalSeconds % 60
        return String(format: "%d:%02d.%d", m, s, fraction)
    }

    /// 長さの表示(3.2s / 1:05.0)
    static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0.0s" }
        let value = max(0, seconds)
        if value < 60 {
            return String(format: "%.1fs", value)
        }
        return precise(value)
    }
}

// MARK: - 波形

/// 素材の一部分の波形を Canvas で描く帯。
/// 波形は TimelineWaveformCache から取り、未読み込みなら非同期に読み込んで差し替える。
struct TimelineWaveformStrip: View {
    let url: URL
    /// 描画する素材上の範囲(秒)
    let sourceStart: Double
    let sourceEnd: Double
    let color: Color
    /// true なら素材をループ再生しているものとして折り返す(BGM)
    var loops: Bool = false
    /// true なら上下対称、false なら下から立ち上がる
    var centered: Bool = false
    /// 波形の高さに掛ける倍率(クリップの音量。1 = そのまま)
    var gain: Float = 1
    /// true なら左右を反転して描く(逆再生のクリップ。表示上の先頭が素材の終わり)
    var reversed: Bool = false

    @State private var waveform: AudioWaveform? = nil
    @State private var loadedPath: String = ""

    var body: some View {
        let urlPath = url.path
        let current: AudioWaveform? = (loadedPath == urlPath ? waveform : nil)
            ?? TimelineWaveformCache.shared.cached(for: url)
        let start = sourceStart
        let end = sourceEnd
        let looping = loops
        let symmetric = centered
        let fill = color
        let scale = max(0, gain)
        let mirrored = reversed

        Canvas { context, size in
            guard let wf = current, size.width >= 2, size.height >= 1, end > start else { return }
            let loop = looping ? wf.duration : 0
            let secondsPerPoint = (end - start) / Double(size.width)
            // 波形の区切りは素材の時刻に固定する(見えている左端に合わせると、横に動かすたびに区切りがずれて
            // 波形が揺れたり流れたりして見えた)。拡大・縮小でも細かく変わらないよう、区切りの幅は 2 倍ずつの段にそろえる
            let rawBin = 2 * secondsPerPoint
            let bin = rawBin > 0 && rawBin.isFinite ? pow(2, log2(rawBin).rounded()) : 0
            var shape = Path()
            if !mirrored, bin > 0, bin.isFinite, secondsPerPoint > 0 {
                let gridStart = (start / bin).rounded(.down) * bin
                let count = max(1, min(Int(((end - gridStart) / bin).rounded(.up)), 4000))
                let peaks = TimelineWaveformStrip.peaks(wf, from: gridStart, to: gridStart + Double(count) * bin,
                                                        count: count, loop: loop)
                guard !peaks.isEmpty else { return }
                let step = CGFloat(bin / secondsPerPoint)
                let x0 = CGFloat((gridStart - start) / secondsPerPoint)
                let barWidth = max(1, step - 1)
                for (i, p) in peaks.enumerated() {
                    let v = CGFloat(min(max(p * scale, 0), 1))
                    let x = x0 + CGFloat(i) * step
                    let h = max(1, v * size.height)
                    let y = symmetric ? (size.height - h) / 2 : size.height - h
                    shape.addRect(CGRect(x: x, y: y, width: barWidth, height: h))
                }
            } else {
                // 逆再生(左右反転)は見えている範囲を等分する
                let count = max(1, min(Int(size.width / 2), 4000))
                var peaks = TimelineWaveformStrip.peaks(wf, from: start, to: end, count: count, loop: loop)
                guard !peaks.isEmpty else { return }
                if mirrored { peaks.reverse() }
                let step = size.width / CGFloat(count)
                let barWidth = max(1, step - 1)
                for (i, p) in peaks.enumerated() {
                    let v = CGFloat(min(max(p * scale, 0), 1))
                    let x = CGFloat(i) * step
                    let h = max(1, v * size.height)
                    let y = symmetric ? (size.height - h) / 2 : size.height - h
                    shape.addRect(CGRect(x: x, y: y, width: barWidth, height: h))
                }
            }
            context.fill(shape, with: .color(fill))
        }
        .clipped()
        .allowsHitTesting(false)
        .task(id: urlPath) {
            if let hit = TimelineWaveformCache.shared.cached(for: url) {
                waveform = hit
                loadedPath = urlPath
                return
            }
            let loaded = await TimelineWaveformCache.shared.waveform(for: url)
            if Task.isCancelled { return }
            if let loaded {
                waveform = loaded
                loadedPath = urlPath
            }
        }
    }

    /// 表示範囲 [start, end) を count 本にリサンプリング。素材の終端より先は 0。
    /// loop > 0 なら素材をループ再生しているものとして折り返す。
    static func peaks(_ wf: AudioWaveform, from start: Double, to end: Double,
                      count: Int, loop: Double) -> [Float] {
        guard count > 0, start.isFinite, end.isFinite, end > start else { return [] }
        if loop > 0.01, loop.isFinite {
            var result: [Float] = []
            result.reserveCapacity(count)
            let span = (end - start) / Double(count)
            guard span > 0, span.isFinite else { return [] }
            var i = 0
            var guardCount = 0
            while i < count && guardCount < 10_000 {
                guardCount += 1
                let t = max(0, start + Double(i) * span)
                let cycle = (t / loop).rounded(.down)
                let local = max(0, t - cycle * loop)
                let remaining = max(0, loop - local)
                let ratio = remaining / span
                let n: Int
                if ratio.isFinite, ratio < Double(count - i) {
                    n = max(1, Int(ratio.rounded(.up)))
                } else {
                    n = count - i
                }
                result.append(contentsOf: clipped(wf, from: local, to: local + Double(n) * span, count: n))
                i += n
            }
            return result
        }
        return clipped(wf, from: start, to: end, count: count)
    }

    /// 素材の長さを越える部分と負の時刻を 0 で埋めたリサンプリング(常に count 個を返す)
    private static func clipped(_ wf: AudioWaveform, from start: Double, to end: Double, count: Int) -> [Float] {
        guard count > 0, end > start else { return [] }
        let limit = wf.duration > 0 ? wf.duration : Double(wf.peaks.count) / max(wf.samplesPerSecond, 1)
        let from = max(0, start)
        if from >= limit || end <= 0 || from >= end {
            return [Float](repeating: 0, count: count)
        }
        let total = end - start
        // 負の時刻ぶんは先頭を 0 で埋める
        let leading = start < 0 ? Int((Double(count) * (0 - start) / total).rounded(.down)) : 0
        var result = [Float](repeating: 0, count: min(leading, count))
        if end <= limit {
            let n = count - result.count
            result.append(contentsOf: padded(wf.peaks(from: from, to: end, count: n), to: n))
            return result
        }
        let inside = Int((Double(count) * (limit - from) / total).rounded(.down))
        let n = max(0, min(inside, count - result.count))
        result.append(contentsOf: padded(wf.peaks(from: from, to: limit, count: n), to: n))
        if result.count < count {
            result.append(contentsOf: [Float](repeating: 0, count: count - result.count))
        }
        return result
    }

    private static func padded(_ values: [Float], to count: Int) -> [Float] {
        guard count > 0 else { return [] }
        if values.count >= count { return Array(values.prefix(count)) }
        return values + [Float](repeating: 0, count: count - values.count)
    }
}

// MARK: - 映像クリップ

struct TimelineClipView: View {
    let clip: Clip
    let screenX: CGFloat
    let fullWidth: CGFloat
    let visibleX: CGFloat
    let visibleWidth: CGFloat
    let pointsPerSecond: CGFloat
    let height: CGFloat
    let isSelected: Bool
    let isLifted: Bool

    /// サムネイル・波形の位置計算に使う「平均の速度」。
    /// 速度カーブが有効なときはトリミング後の長さ ÷ 出力の長さ、それ以外は clip.speed
    static func effectiveSpeed(of clip: Clip) -> Double {
        if clip.speedCurve.enabled {
            let out = clip.outputDuration
            guard out > 0.0001, clip.trimmedDuration > 0 else { return max(clip.speed, 0.01) }
            let s = clip.trimmedDuration / out
            return s.isFinite && s > 0.01 ? s : max(clip.speed, 0.01)
        }
        return max(clip.speed, 0.01)
    }

    var body: some View {
        let speed = TimelineClipView.effectiveSpeed(of: clip)
        let pps = max(pointsPerSecond, 0.0001)
        let tileW = TimelineMetrics.tileWidth
        let isStill = clip.isStill
        let isReversed = clip.isReversed && clip.reversedURL != nil
        // 静止画クリップは画像そのものをサムネイルにする(時刻は使わない)
        let tileURL: URL = isStill ? (clip.stillImageURL ?? clip.url) : clip.url
        // 元素材の 0 秒を基準にしたポイント位置(トリムしてもサムネイルがずれない)
        let startPts = CGFloat(clip.startTime / speed) * pps
        let endPts = CGFloat(clip.endTime / speed) * pps
        let localLeft = visibleX - screenX
        let tiles = TimelineClipView.tileIndices(startPts: startPts, endPts: endPts, localLeft: localLeft,
                                                 visibleWidth: visibleWidth, tileWidth: tileW)
        let tileSpan = Double(tileW / pps) * speed
        let badgeX = TimelineMetrics.stickyLabelX(trueX: screenX, visibleX: visibleX,
                                                   visibleWidth: visibleWidth, labelWidth: 60)
        let showsBadges = visibleWidth > 28
        let hasSpeedCurve = clip.speedCurve.enabled
        let hasGeometry = !clip.geometry.isIdentity

        ZStack(alignment: .topLeading) {
            VM.Palette.placeholder

            ForEach(tiles, id: \.self) { j in
                let gridCenter = Double((CGFloat(j) * tileW + tileW / 2) / pps) * speed
                // 逆再生は表示上の先頭が元素材の終わりになる(時刻を鏡像にする)
                let sourceCenter = isReversed ? (clip.startTime + clip.endTime - gridCenter) : gridCenter
                TimelineThumbnailTile(url: tileURL,
                                      time: TimelineThumbnailCache.quantizedTime(sourceCenter, tileSpan: tileSpan,
                                                                                 duration: clip.duration),
                                      placeholder: clip.thumbnail,
                                      isImage: isStill)
                    .frame(width: tileW, height: height)
                    .clipped()
                    .offset(x: CGFloat(j) * tileW - startPts - localLeft)
            }


            if showsBadges {
                HStack(spacing: 3) {
                    if hasSpeedCurve {
                        TimelineClipBadge(systemName: "point.topleft.down.curvedto.point.bottomright.up")
                    } else if abs(clip.speed - 1) > 0.001 {
                        Text(String(format: "%.1fx", clip.speed))
                            .font(.system(size: 9, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.black.opacity(0.6), in: Capsule())
                    }
                    if isReversed {
                        TimelineClipBadge(systemName: "backward.fill")
                    }
                    if hasGeometry {
                        TimelineClipBadge(systemName: "crop")
                    }
                    if isStill {
                        TimelineClipBadge(systemName: "photo.fill")
                    }
                    if clip.isMuted {
                        TimelineClipBadge(systemName: "speaker.slash.fill")
                    }
                }
                .padding(4)
                .offset(x: badgeX)
            }
        }
        .frame(width: visibleWidth, height: height, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        .overlay {
            // 切れ目が分かるよう、すべてのクリップに細い縁をつける(選択中は太い白)
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .stroke(isSelected ? VM.Track.selection : Color.white.opacity(0.35), lineWidth: isSelected ? 2 : 1)
        }
        .contentShape(Rectangle())
        .scaleEffect(isLifted ? 1.06 : 1)
        .shadow(color: Color.black.opacity(isLifted ? 0.6 : 0), radius: isLifted ? 8 : 0, x: 0, y: isLifted ? 4 : 0)
        .opacity(isLifted ? 0.92 : 1)
    }

    /// 見えている範囲に入るサムネイル番号(元素材基準の格子)
    static func tileIndices(startPts: CGFloat, endPts: CGFloat, localLeft: CGFloat,
                            visibleWidth: CGFloat, tileWidth: CGFloat) -> [Int] {
        guard tileWidth > 0, startPts.isFinite, endPts.isFinite, localLeft.isFinite,
              visibleWidth.isFinite, endPts > startPts else { return [] }
        let a = (startPts + localLeft) / tileWidth
        let b = (startPts + localLeft + visibleWidth) / tileWidth
        let c = max(endPts - 0.5, 0) / tileWidth
        guard a.isFinite, b.isFinite, c.isFinite, a < 10_000_000, b < 10_000_000 else { return [] }
        let first = max(0, Int(a.rounded(.down)))
        var last = min(Int(b.rounded(.down)), Int(c.rounded(.down)))
        guard last >= first else { return [] }
        last = min(last, first + 60)
        return Array(first...last)
    }
}

/// クリップの左上に並べる小さな丸いバッジ(アイコン 1 つ)
struct TimelineClipBadge: View {
    let systemName: String

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 8, weight: .bold))
            .foregroundStyle(Color.white)
            .frame(width: 10, height: 10)
            .padding(3)
            .background(Color.black.opacity(0.6), in: Circle())
    }
}

// MARK: - クリップ間のトランジションのバッジ

struct TimelineTransitionBadge: View {
    let type: TransitionType
    let isSelected: Bool

    /// 種類ごとのアイコン(似たものはまとめる)
    static func iconName(for type: TransitionType) -> String {
        switch type {
        case .dissolve: return "circle.lefthalf.filled"
        case .fadeBlack: return "moon.fill"
        case .fadeWhite, .flash, .lightLeak, .exposureFlash: return "sun.max.fill"
        case .slideLeft, .whipLeft, .coverLeft: return "arrow.left"
        case .slideRight, .whipRight, .coverRight: return "arrow.right"
        case .slideUp: return "arrow.up"
        case .slideDown: return "arrow.down"
        case .zoomIn, .zoomBlur: return "plus.magnifyingglass"
        case .zoomOut: return "minus.magnifyingglass"
        case .wipeLeft, .wipeRight, .wipeUp, .wipeDown, .bars: return "rectangle.split.2x1"
        case .blur: return "drop.fill"
        case .irisOpen, .irisClose: return "circle.dashed"
        case .spin, .swirl: return "arrow.clockwise"
        case .glitch, .pixelate: return "square.grid.3x3.fill"
        default: return "arrow.left.arrow.right"
        }
    }

    var body: some View {
        ZStack {
            Circle()
                .fill(Color.white)
            Image(systemName: Self.iconName(for: type))
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(Color.black)
        }
        .frame(width: TimelineMetrics.transitionBadgeSize, height: TimelineMetrics.transitionBadgeSize)
        .overlay {
            Circle()
                .stroke(isSelected ? VM.Palette.accent : Color.black.opacity(0.6), lineWidth: 1.5)
        }
        .shadow(color: Color.black.opacity(0.5), radius: 2, x: 0, y: 1)
        .contentShape(Circle())
        .accessibilityLabel("トランジション: \(type.displayName)")
    }
}

/// トランジションの無い切れ目に出す小さな白いボタン(縦の線 1 本)
struct TimelineTransitionAddButton: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 4)
            .fill(Color.white.opacity(0.92))
            .overlay {
                Capsule()
                    .fill(Color.black.opacity(0.75))
                    .frame(width: 2, height: TimelineMetrics.transitionAddSize * 0.5)
            }
            .frame(width: TimelineMetrics.transitionAddSize, height: TimelineMetrics.transitionAddSize)
            .shadow(color: Color.black.opacity(0.5), radius: 2, x: 0, y: 1)
            .accessibilityLabel("トランジション")
            .accessibilityAddTraits(.isButton)
    }
}

// MARK: - トランジションがかかっている範囲の帯

struct TimelineTransitionRange: View {
    let seconds: Double
    let isSelected: Bool

    var body: some View {
        let tint = isSelected ? VM.Palette.accent : Color.white
        GeometryReader { geo in
            ZStack(alignment: .bottom) {
                // 斜線の帯(前のクリップと次のクリップが混ざる区間)
                Canvas { context, size in
                    let step: CGFloat = 6
                    var path = Path()
                    var x: CGFloat = -size.height
                    while x < size.width {
                        path.move(to: CGPoint(x: x, y: size.height))
                        path.addLine(to: CGPoint(x: x + size.height, y: 0))
                        x += step
                    }
                    context.stroke(path, with: .color(tint.opacity(0.35)), lineWidth: 1.5)
                }
                .background(tint.opacity(0.18))
                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .stroke(tint.opacity(0.9), lineWidth: 1.5)
                }

                // 長さ(帯が広いときだけ)
                if geo.size.width >= 34 {
                    Text("\(String(format: "%.1f", seconds))秒")
                        .font(.system(size: 9, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Color.black.opacity(0.65), in: Capsule())
                        .padding(.bottom, 3)
                }
            }
        }
    }
}

// MARK: - J カット / L カットの音声バー(映像クリップの直下のレーン)

struct TimelineSplitAudioLane: View {
    /// 各バーの x と幅(レーン内のローカル座標)
    let bars: [CGRect]

    var body: some View {
        let rects = bars
        Canvas { context, size in
            guard size.height > 0 else { return }
            let inset: CGFloat = size.height >= 3 ? 0.5 : 0
            for bar in rects {
                let rect = CGRect(x: bar.minX, y: inset, width: bar.width, height: max(1, size.height - inset * 2))
                context.fill(Path(roundedRect: rect, cornerRadius: min(1.5, rect.height / 2)),
                             with: .color(TimelineMetrics.splitAudioColor))
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - トリムハンドル

struct TimelineTrimHandle: View {
    /// 部品の左端のつまみか(外側 = 左だけ角を丸める)
    var leading: Bool = true

    var body: some View {
        let radius: CGFloat = 6
        ZStack {
            UnevenRoundedRectangle(topLeadingRadius: leading ? radius : 0,
                                   bottomLeadingRadius: leading ? radius : 0,
                                   bottomTrailingRadius: leading ? 0 : radius,
                                   topTrailingRadius: leading ? 0 : radius,
                                   style: .continuous)
                .fill(VM.Track.selectedEdge)
            Image(systemName: leading ? "chevron.compact.left" : "chevron.compact.right")
                .font(.system(size: 13, weight: .heavy))
                .foregroundStyle(VM.Palette.onInk.opacity(0.6))
        }
        .shadow(color: Color.black.opacity(0.35), radius: 1.5)
        .contentShape(Rectangle())
    }
}

/// トリムハンドルの掴める範囲(幅 44pt)。見た目(約 14pt)は部品の端のすぐ外側に付け、
/// 掴める範囲は端をはさんで内側(inset)と外側に分ける。leading = true なら部品の左端に付くハンドル(見た目は右寄せ)
struct TimelineTrimHandleHitArea: View {
    let leading: Bool
    /// 掴める範囲のうち部品の内側に入っている幅
    var inset: CGFloat = 0

    var body: some View {
        let visual = TimelineMetrics.handleVisualWidth
        TimelineTrimHandle(leading: leading)
            .frame(width: visual)
            .padding(leading ? .trailing : .leading, inset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: leading ? .trailing : .leading)
            .contentShape(Rectangle())
    }
}

/// 選択中の部品の枠(上下の帯で左右のハンドルをつなぐ)と、長さのバッジ
struct TimelineSelectionFrame: View {
    /// 見えている範囲の幅
    let visibleWidth: CGFloat
    let height: CGFloat
    /// 部品の長さ(秒、トリム中は刻々と変わる)
    let duration: Double
    /// バッジの x(見えている範囲内のローカル座標)
    let badgeX: CGFloat

    var body: some View {
        let bar = TimelineMetrics.selectionBarThickness
        let showsBadge = visibleWidth >= 34 && height >= 16
        ZStack(alignment: .topLeading) {
            // 上下の帯(左右のつまみと同じ白で、すき間なくつなぐ)
            Rectangle()
                .fill(VM.Track.selectedEdge)
                .frame(width: max(0, visibleWidth), height: bar)
                .shadow(color: Color.black.opacity(0.35), radius: 1)
            Rectangle()
                .fill(VM.Track.selectedEdge)
                .frame(width: max(0, visibleWidth), height: bar)
                .shadow(color: Color.black.opacity(0.35), radius: 1)
                .offset(y: max(0, height - bar))
            if showsBadge {
                Text(TimelineFormat.duration(duration))
                    .font(.system(size: 9, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(Color.black.opacity(0.7), in: Capsule())
                    .offset(x: badgeX + 4, y: bar + 1)
            }
        }
        .frame(width: max(0, visibleWidth), height: height, alignment: .topLeading)
        .allowsHitTesting(false)
    }
}

/// トラック左端の段の名前(V1・A1 など。画面に固定、半透明)
struct TimelineTrackLabelChip: View {
    let label: String
    let rowHeight: CGFloat
    /// 段を選んでいる(V2・V3 … をタップして、追加先にした)
    var isSelected: Bool = false
    /// タップで段を選べる(オーバーレイの段だけ)
    var tappable: Bool = false

    var body: some View {
        let h = min(TimelineMetrics.trackChipSize, max(12, rowHeight - 2))
        Text(label)
            .font(.system(size: max(9, h * 0.46), weight: .bold, design: .rounded))
            .foregroundStyle(isSelected ? VM.Palette.onAccentLabel : Color.white)
            .lineLimit(1)
            .padding(.horizontal, 4)
            .frame(minWidth: h, minHeight: h, maxHeight: h)
            .background(isSelected ? VM.Palette.accent : VM.Track.chip,
                        in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .opacity(isSelected ? 1 : VM.Track.chipOpacity(tappable ? 0.8 : 0.6))
            // 小さいので、押せる範囲は周りに広げる
            .padding(4)
            .contentShape(Rectangle())
            .padding(-4)
            .allowsHitTesting(tappable)
    }
}

/// トラック左端の小さなアイコン(画面に固定、半透明)
struct TimelineTrackChip: View {
    let systemName: String
    let rowHeight: CGFloat

    var body: some View {
        let size = min(TimelineMetrics.trackChipSize, rowHeight)
        Image(systemName: systemName)
            .font(.system(size: max(8, size * 0.45), weight: .semibold))
            .foregroundStyle(Color.white)
            .frame(width: size, height: size)
            .background(VM.Track.chip, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .opacity(VM.Track.chipOpacity(0.5))
            .allowsHitTesting(false)
    }
}

/// スクラブ中に再生位置の上に出す時刻の吹き出し
struct TimelineTimeBubble: View {
    let time: Double

    var body: some View {
        Text(TimelineFormat.precise(time))
            .font(.system(size: 11, weight: .semibold, design: .monospaced))
            .foregroundStyle(VM.Palette.onInk)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(VM.Track.playhead, in: Capsule())
            .shadow(color: Color.black.opacity(0.4), radius: 2, x: 0, y: 1)
            .fixedSize()
            .allowsHitTesting(false)
    }
}

/// トラック行を縦スクロールできるときの細いつまみ
struct TimelineScrollIndicator: View {
    let offset: CGFloat
    let maxOffset: CGFloat
    let viewportHeight: CGFloat

    var body: some View {
        let contentHeight: CGFloat = viewportHeight + max(0, maxOffset)
        let ratio: CGFloat = contentHeight > 0 ? viewportHeight / contentHeight : 1
        let thumbHeight: CGFloat = max(16, viewportHeight * ratio)
        let travel: CGFloat = max(0, viewportHeight - thumbHeight)
        let progress: CGFloat = maxOffset > 0 ? min(max(0, offset / maxOffset), 1) : 0
        let thumbY: CGFloat = travel * progress
        ZStack(alignment: .top) {
            Capsule()
                .fill(VM.Palette.ink.opacity(0.45))
                .frame(height: thumbHeight)
                .offset(y: thumbY)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .allowsHitTesting(false)
    }
}

/// 最後のクリップの後ろに出す「+」タイル(見た目のみ。タップは呼び出し側の Button)
struct TimelineAddTile: View {
    let height: CGFloat

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(VM.Palette.wash.opacity(0.12))
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(VM.Palette.ink.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            Image(systemName: "plus")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(VM.Palette.ink.opacity(0.85))
        }
        .frame(width: TimelineMetrics.addTileWidth, height: height)
        .contentShape(Rectangle())
    }
}

// MARK: - キーフレームのひし形(選択中のテキスト / 重ね合わせのバーの上に描く)

struct TimelineKeyframeDiamonds: View {
    /// 部品の開始からの相対秒
    let times: [Double]
    let pointsPerSecond: CGFloat
    /// バーの実際の左端(画面座標)と、見えている範囲の左端
    let screenX: CGFloat
    let visibleX: CGFloat

    var body: some View {
        let pps = max(pointsPerSecond, 0.0001)
        let left = screenX
        let origin = visibleX
        let values = times
        Canvas { context, size in
            let r: CGFloat = 4
            let cy = size.height / 2
            for t in values {
                guard t.isFinite else { continue }
                let x = left + CGFloat(t) * pps - origin
                guard x.isFinite, x >= -r, x <= size.width + r else { continue }
                var p = Path()
                p.move(to: CGPoint(x: x, y: cy - r))
                p.addLine(to: CGPoint(x: x + r, y: cy))
                p.addLine(to: CGPoint(x: x, y: cy + r))
                p.addLine(to: CGPoint(x: x - r, y: cy))
                p.closeSubpath()
                context.fill(p, with: .color(Color.white))
                context.stroke(p, with: .color(Color.black.opacity(0.7)), lineWidth: 1)
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - 重ね合わせ(Bロール / ワイプ / 写真)

struct TimelineOverlayBar: View {
    let overlay: OverlayClip
    let labelX: CGFloat
    let visibleWidth: CGFloat
    let height: CGFloat
    let isSelected: Bool

    var body: some View {
        let thumbW = height
        let showsThumb = visibleWidth - labelX >= thumbW + 4
        // 動画は素材上の開始位置のコマ、写真はそのまま
        let thumbTime = overlay.isImage
            ? 0
            : TimelineThumbnailCache.quantizedTime(overlay.sourceStart, tileSpan: 1, duration: overlay.sourceDuration)

        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(TimelineMetrics.overlayColor)
            HStack(spacing: 4) {
                if showsThumb {
                    TimelineThumbnailTile(url: overlay.url,
                                          time: thumbTime,
                                          placeholder: nil,
                                          isImage: overlay.isImage)
                        .frame(width: thumbW, height: height)
                        .clipped()
                }
                Image(systemName: overlay.isImage ? "photo.fill" : "film.fill")
                    .font(.system(size: 9, weight: .bold))
                    .padding(.leading, showsThumb ? 0 : 6)
                Text(overlay.name.isEmpty ? " " : overlay.name)
                    .font(.system(size: 10, weight: .semibold))
                    .lineLimit(1)
                if overlay.blendMode != nil {
                    Image(systemName: "circle.lefthalf.filled")
                        .font(.system(size: 9, weight: .bold))
                }
            }
            .foregroundStyle(VM.Track.onStrong)
            .padding(.trailing, 6)
            .frame(maxWidth: max(0, visibleWidth - labelX), alignment: .leading)
            .offset(x: labelX)
        }
        .frame(width: visibleWidth, height: height, alignment: .leading)
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .stroke(VM.Track.selectedEdge, lineWidth: 2)
            }
        }
        .contentShape(Rectangle())
    }
}

// MARK: - ナレーション

struct TimelineNarrationBar: View {
    let clip: NarrationClip
    let screenX: CGFloat
    let visibleX: CGFloat
    let visibleWidth: CGFloat
    let pointsPerSecond: CGFloat
    let labelX: CGFloat
    let height: CGFloat
    let isSelected: Bool
    /// A の段の音声(リンク中・リンク解除)は色とアイコンを変える。速度を変えたクリップは波形を出さない
    var color: Color = TimelineMetrics.narrationColor
    var iconName: String = "mic.fill"
    var showsWaveform: Bool = true

    var body: some View {
        let pps = max(pointsPerSecond, 0.0001)
        let localLeft = visibleX - screenX
        // 見えている範囲に対応する音声ファイル上の秒
        let waveStart = clip.sourceStart + Double(localLeft / pps)
        let waveEnd = min(clip.sourceEnd, clip.sourceStart + Double((localLeft + visibleWidth) / pps))

        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(color)
            if visibleWidth >= 6 && showsWaveform {
                TimelineWaveformStrip(url: clip.url,
                                      sourceStart: waveStart,
                                      sourceEnd: waveEnd,
                                      color: TimelineMetrics.barWaveformColor,
                                      centered: true)
                    .frame(width: visibleWidth, height: max(1, height - 6))
            }
            HStack(spacing: 4) {
                // 追加した曲(2 曲目以降の BGM)は、マイクではなく音符の絵と、その言語の曲名で出す
                Image(systemName: clip.isMusic ? "music.note" : iconName)
                    .font(.system(size: 9, weight: .bold))
                Text(clip.name.isEmpty ? " " : (clip.isMusic ? BGMTrack.displayName(forStoredName: clip.name) : clip.name))
                    .font(.system(size: 10, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(VM.Track.onStrong)
            .shadow(color: VM.Track.labelShadow(0.5), radius: 1)
            .padding(.horizontal, 6)
            .frame(maxWidth: max(0, visibleWidth - labelX), alignment: .leading)
            .offset(x: labelX)
        }
        .frame(width: visibleWidth, height: height, alignment: .leading)
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .stroke(VM.Track.selectedEdge, lineWidth: 2)
            }
        }
        .contentShape(Rectangle())
    }
}

// MARK: - 字幕

struct TimelineSubtitleCapsule: View {
    let text: String
    let labelX: CGFloat
    let visibleWidth: CGFloat
    let height: CGFloat
    let isSelected: Bool
    /// 要確認の字幕(赤い背景と「!」)
    var isFlagged: Bool = false

    var body: some View {
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isFlagged ? Color.red : TimelineMetrics.subtitleColor)
            HStack(spacing: 3) {
                if isFlagged {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 10, weight: .bold))
                }
                Text(text.isEmpty ? " " : text)
                    .font(.system(size: 10, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(isFlagged ? Color.white : VM.Track.onSoft)
            .padding(.horizontal, 5)
            .frame(maxWidth: max(0, visibleWidth - labelX), alignment: .leading)
            .offset(x: labelX)
        }
        .frame(width: visibleWidth, height: height, alignment: .leading)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(VM.Track.selectedEdge, lineWidth: 2)
            }
        }
        .contentShape(Rectangle())
    }
}

// MARK: - テキスト・ステッカー

struct TimelineTextBar: View {
    let textClip: TextClip
    let labelX: CGFloat
    let visibleWidth: CGFloat
    let height: CGFloat
    let isSelected: Bool

    /// 2 段(上に種類、下に中身)で見せられる高さか
    private var showsTwoRows: Bool { height >= 26 }

    /// 上の段: 種類の名前とアイコン、動き・キーフレームの印
    private func kindRow(_ title: String, systemImage: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: systemImage)
                .font(.system(size: 8, weight: .bold))
            Text(title)
                .font(.system(size: 9, weight: .bold))
                .lineLimit(1)
            badges
        }
        .opacity(0.85)
    }

    /// 動き(イン / アウト)とキーフレームの印
    @ViewBuilder
    private var badges: some View {
        if textClip.animIn != TextAnimationType.none || textClip.animOut != TextAnimationType.none {
            Image(systemName: "sparkles")
                .font(.system(size: 8, weight: .bold))
                .opacity(0.9)
        }
        if !textClip.keyframes.isEmpty {
            Image(systemName: "diamond.fill")
                .font(.system(size: 7, weight: .bold))
                .opacity(0.9)
        }
    }

    var body: some View {
        let isSticker = textClip.isSticker
        let label = textClip.text.trimmingCharacters(in: .whitespacesAndNewlines)
        // 改行のある文は 1 行につなげて見せる
        let oneLine = label.split(whereSeparator: \.isNewline).joined(separator: " ")
        let hasKeyframes = !textClip.keyframes.isEmpty
        let isTwoRowKind = textClip.mosaic == nil && (textClip.vectorSticker != nil || !isSticker)

        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(TimelineMetrics.textColor)
            if showsTwoRows, isTwoRowKind {
                // 2 段: 上に種類(テキスト / ステッカー)、下に中身
                VStack(alignment: .leading, spacing: 1) {
                    if let kind = textClip.vectorSticker {
                        kindRow(String(localized: "ステッカー"), systemImage: kind.category.systemImage)
                        Text(kind.hasText && !label.isEmpty ? oneLine : kind.displayName)
                            .font(.system(size: 11, weight: .semibold))
                            .lineLimit(1)
                    } else {
                        kindRow(String(localized: "テキスト"), systemImage: "textformat")
                        if !oneLine.isEmpty {
                            Text(oneLine)
                                .font(.system(size: 11, weight: .semibold))
                                .lineLimit(1)
                        }
                    }
                }
                .foregroundStyle(VM.Track.onStrong)
                .shadow(color: VM.Track.labelShadow(0.35), radius: 1)
                .padding(.horizontal, 5)
                .frame(maxWidth: max(0, visibleWidth - labelX), alignment: .leading)
                .offset(x: labelX)
            } else {
            HStack(spacing: 4) {
                if let kind = textClip.vectorSticker {
                    // 動くステッカー: カテゴリのアイコン + 名前(文字を入れられる種類はその文字)
                    Image(systemName: kind.category.systemImage)
                        .font(.system(size: 9, weight: .bold))
                    Text(kind.hasText && !label.isEmpty ? label : kind.displayName)
                        .font(.system(size: 10, weight: .semibold))
                        .lineLimit(1)
                } else if isSticker {
                    // ステッカーは絵文字そのものを大きく見せる
                    if label.isEmpty {
                        Image(systemName: "face.smiling")
                            .font(.system(size: 11, weight: .bold))
                    } else {
                        Text(label)
                            .font(.system(size: max(10, height - 8)))
                            .lineLimit(1)
                    }
                } else if let mosaic = textClip.mosaic {
                    // モザイク(FX 行): 種類の名前(モザイク / ぼかし)を出す
                    Image(systemName: "checkerboard.rectangle")
                        .font(.system(size: 9, weight: .bold))
                    Text(mosaic.kind.displayName)
                        .font(.system(size: 10, weight: .semibold))
                        .lineLimit(1)
                } else {
                    Image(systemName: "textformat")
                        .font(.system(size: 9, weight: .bold))
                    Text(label.isEmpty ? String(localized: "テキスト") : label)
                        .font(.system(size: 10, weight: .semibold))
                        .lineLimit(1)
                }
                if textClip.animIn != TextAnimationType.none || textClip.animOut != TextAnimationType.none {
                    Image(systemName: "sparkles")
                        .font(.system(size: 8, weight: .bold))
                        .opacity(0.9)
                }
                if hasKeyframes {
                    Image(systemName: "diamond.fill")
                        .font(.system(size: 7, weight: .bold))
                        .opacity(0.9)
                }
            }
            .foregroundStyle(VM.Track.onStrong)
            .shadow(color: VM.Track.labelShadow(0.35), radius: 1)
            .padding(.horizontal, 5)
            .frame(maxWidth: max(0, visibleWidth - labelX), alignment: .leading)
            .offset(x: labelX)
            }
        }
        .frame(width: visibleWidth, height: height, alignment: .leading)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(VM.Track.selectedEdge, lineWidth: 2)
            }
        }
        .contentShape(Rectangle())
    }
}

// MARK: - 手書き

struct TimelineDrawingBar: View {
    let drawing: DrawingClip
    let labelX: CGFloat
    let visibleWidth: CGFloat
    let height: CGFloat
    let isSelected: Bool

    var body: some View {
        let count = drawing.strokes.count
        let label: String = count > 0 ? String(localized: "手書き \(count)") : String(localized: "手書き")
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(TimelineMetrics.drawingColor)
            HStack(spacing: 3) {
                Image(systemName: "scribble")
                    .font(.system(size: 9, weight: .bold))
                if visibleWidth - labelX >= 48 {
                    Text(label)
                        .font(.system(size: 9, weight: .semibold))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(VM.Track.onStrong)
            .padding(.horizontal, 5)
            .frame(maxWidth: max(0, visibleWidth - labelX), alignment: .leading)
            .offset(x: labelX)
        }
        .frame(width: visibleWidth, height: height, alignment: .leading)
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .stroke(VM.Track.selectedEdge, lineWidth: 2)
            }
        }
        .contentShape(Rectangle())
    }
}

// MARK: - BGM

struct TimelineAudioBar: View {
    let name: String
    let labelX: CGFloat
    let visibleWidth: CGFloat
    let height: CGFloat
    let isSelected: Bool
    /// 波形を描く BGM ファイル(nil なら描かない)
    var waveformURL: URL? = nil
    /// 見えている範囲で鳴る曲の位置(秒。曲より長いときは頭に戻ってループする)
    var visibleStartTime: Double = 0
    var visibleEndTime: Double = 0

    var body: some View {
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(TimelineMetrics.audioColor)
            if let waveformURL, visibleEndTime > visibleStartTime, visibleWidth >= 6 {
                TimelineWaveformStrip(url: waveformURL,
                                      sourceStart: visibleStartTime,
                                      sourceEnd: visibleEndTime,
                                      color: TimelineMetrics.barWaveformColor,
                                      loops: true,
                                      centered: true)
                    .frame(width: visibleWidth, height: max(1, height - 6))
            }
            HStack(spacing: 4) {
                Image(systemName: "music.note")
                    .font(.system(size: 10, weight: .bold))
                Text(name)
                    .font(.system(size: 10, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(VM.Track.onStrong)
            .shadow(color: VM.Track.labelShadow(0.5), radius: 1)
            .padding(.horizontal, 6)
            .frame(maxWidth: max(0, visibleWidth - labelX), alignment: .leading)
            .offset(x: labelX)
        }
        .frame(width: visibleWidth, height: height, alignment: .leading)
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .stroke(VM.Track.selectedEdge, lineWidth: 2)
            }
        }
        .contentShape(Rectangle())
    }
}

// MARK: - マーカー(目盛りの上の旗)

/// メモ・チャプターのマーカー。旗竿がマーカーの時刻、右に名前の旗
struct TimelineMarkerFlag: View {
    let marker: TimelineMarker
    let isSelected: Bool

    /// 旗竿を含めた全体の幅(名前の長さに応じて変わる、上限あり)
    static func width(for marker: TimelineMarker) -> CGFloat {
        let name = marker.name.trimmingCharacters(in: .whitespacesAndNewlines)
        var w: CGFloat = TimelineMetrics.markerPoleWidth + 8 + 10
        if !name.isEmpty {
            let font = UIFont.systemFont(ofSize: 9, weight: .semibold)
            let textW = (name as NSString).size(withAttributes: [.font: font]).width
            let clamped = min(textW.isFinite ? ceil(textW) + 1 : 0, TimelineMetrics.markerLabelMaxWidth)
            w += 3 + clamped
        }
        return w
    }

    var body: some View {
        let kind = marker.kind
        let color = TimelineMetrics.markerColor(for: kind)
        let name = marker.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let flagH = TimelineMetrics.markerFlagHeight
        let poleW = TimelineMetrics.markerPoleWidth
        let totalW = TimelineMarkerFlag.width(for: marker)
        let rulerH = TimelineMetrics.rulerHeight

        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(color)
                .frame(width: poleW, height: rulerH)
            HStack(spacing: 3) {
                Image(systemName: kind == .chapter ? "bookmark.fill" : "flag.fill")
                    .font(.system(size: 8, weight: .bold))
                if !name.isEmpty {
                    Text(name)
                        .font(.system(size: 9, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .foregroundStyle(Color.black.opacity(0.85))
            .padding(.horizontal, 4)
            .frame(width: max(0, totalW - poleW), height: flagH, alignment: .leading)
            .background(color, in: UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: 0,
                                                           bottomTrailingRadius: 4, topTrailingRadius: 4,
                                                           style: .continuous))
            .offset(x: poleW)
        }
        .frame(width: totalW, height: rulerH, alignment: .topLeading)
        .overlay(alignment: .topLeading) {
            if isSelected {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .stroke(VM.Track.selectedEdge, lineWidth: 1.5)
                    .frame(width: totalW, height: flagH)
            }
        }
        .contentShape(Rectangle())
        .accessibilityLabel("\(kind.displayName) \(name)")
    }
}

/// ビートマーカーの小さな目印(目盛りの下端に並ぶ灰色の点)
struct TimelineBeatTicks: View {
    /// 各ビートの画面 x 座標
    let xs: [CGFloat]
    /// 選択中のビートの x(強調表示)
    let selectedX: CGFloat?

    var body: some View {
        let positions = xs
        let highlighted = selectedX
        Canvas { context, size in
            var path = Path()
            for x in positions where x.isFinite {
                path.addRect(CGRect(x: x - 1, y: size.height - 7, width: 2, height: 7))
            }
            context.fill(path, with: .color(TimelineMetrics.markerBeatColor))
            if let hx = highlighted, hx.isFinite {
                let rect = CGRect(x: hx - 1.5, y: size.height - 11, width: 3, height: 11)
                context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(VM.Palette.ink))
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - 目盛り

struct TimelineRulerView: View {
    /// タイムライン 0 秒の画面 x 座標
    let originX: CGFloat
    let pointsPerSecond: CGFloat
    let totalDuration: Double

    private static let majorSteps: [Double] = [1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600]

    static func majorStep(pps: CGFloat) -> Double {
        for s in majorSteps where CGFloat(s) * pps >= 56 {
            return s
        }
        return 3600
    }

    static func minorDivisions(major: Double, pps: CGFloat) -> Int {
        let candidates: [Int]
        switch major {
        case 1, 10, 600: candidates = [10, 5, 2]
        case 2, 120: candidates = [4, 2]
        case 5, 300: candidates = [5]
        case 15, 900: candidates = [3]
        case 30, 1800: candidates = [6, 3]
        default: candidates = [6, 4, 2]
        }
        for d in candidates where CGFloat(major) * pps / CGFloat(d) >= 12 {
            return d
        }
        return 1
    }

    var body: some View {
        let origin = originX
        let pps = max(pointsPerSecond, 0.0001)
        Canvas { context, size in
            let major = TimelineRulerView.majorStep(pps: pps)
            let divisions = TimelineRulerView.minorDivisions(major: major, pps: pps)
            let minor = major / Double(divisions)
            let startT = max(0, Double((0 - origin) / pps) - minor)
            let endT = Double((size.width - origin) / pps) + minor
            guard endT >= 0, minor > 0, startT.isFinite, endT.isFinite else { return }
            var i = Int((startT / minor).rounded(.down))
            let lastI = Int((endT / minor).rounded(.up))
            // 上段はマーカーの旗のために空けておき、時刻は下段に描く
            let labelY = max(size.height / 2, size.height - 7.5)
            var guardCount = 0
            while i <= lastI && guardCount < 2000 {
                guardCount += 1
                if i >= 0 {
                    let t = Double(i) * minor
                    let x = origin + CGFloat(t) * pps
                    if i % divisions == 0 {
                        let label = Text(TimelineFormat.label(t))
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(VM.Palette.ink.opacity(0.6))
                        context.draw(label, at: CGPoint(x: x, y: labelY), anchor: .center)
                    } else {
                        let dot = CGRect(x: x - 1, y: labelY - 1, width: 2, height: 2)
                        context.fill(Path(ellipseIn: dot), with: .color(VM.Palette.ink.opacity(0.3)))
                    }
                }
                i += 1
            }
        }
    }
}

// MARK: - 再生位置(中央固定の白線)

struct TimelinePlayheadView: View {
    var body: some View {
        VStack(spacing: 0) {
            Capsule()
                .fill(VM.Track.playhead)
                .frame(width: 8, height: 4)
            Rectangle()
                .fill(VM.Track.playhead)
                .frame(width: 2)
        }
        .shadow(color: Color.black.opacity(0.5), radius: 1.5)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// 複数選択モードでクリップの左上に出すチェック
struct TimelineMultiSelectBadge: View {
    let isOn: Bool

    var body: some View {
        ZStack {
            Circle()
                .fill(isOn ? Color.white : Color.black.opacity(0.45))
            Circle()
                .stroke(Color.white, lineWidth: 1.5)
            if isOn {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color.black)
            }
        }
        .frame(width: 18, height: 18)
    }
}

/// 中だるみチェックの帯(緑 = テンポよい、黄 = 少しゆるい、赤 = 中だるみ)
struct TimelinePacingStrip: View {
    let segments: [PacingSegment]
    let originX: CGFloat
    let pointsPerSecond: CGFloat

    static func color(for level: PacingLevel) -> Color {
        switch level {
        case .good: return Color(red: 0.25, green: 0.78, blue: 0.42)
        case .loose: return Color(red: 0.98, green: 0.78, blue: 0.20)
        case .dull: return Color(red: 0.93, green: 0.27, blue: 0.27)
        }
    }

    var body: some View {
        Canvas { context, size in
            for segment in segments {
                let x0 = originX + CGFloat(segment.start) * pointsPerSecond
                let x1 = originX + CGFloat(segment.end) * pointsPerSecond
                guard x1 > 0, x0 < size.width else { continue }
                let rect = CGRect(x: x0, y: 0, width: max(1, x1 - x0 - 1), height: size.height)
                context.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: .color(Self.color(for: segment.level)))
            }
        }
    }
}

// MARK: - V1 の下の音声の波形

/// V1(メイン映像)の下に、クリップごとの音の大きさを波形で出す段。
/// 音量(そろえたゲイン × クリップの音量)を反映し、消音・音声なしのクリップは平らな線にする
struct TimelineClipAudioLane: View {
    let items: [TimelineClipItem]
    let pointsPerSecond: CGFloat
    let height: CGFloat

    var body: some View {
        let pps = max(pointsPerSecond, 0.0001)
        ZStack(alignment: .topLeading) {
            ForEach(items) { item in
                let clip = item.clip
                let speed = TimelineClipView.effectiveSpeed(of: clip)
                let localLeft = item.visibleX - item.screenX
                // 見えている範囲の元素材の秒。逆再生は表示上の先頭が元素材の終わり(サムネイルと同じ鏡像)
                let isReversed = clip.isReversed && clip.reversedURL != nil
                let visibleFrom = Double(localLeft / pps) * speed
                let visibleTo = Double((localLeft + item.visibleWidth) / pps) * speed
                let waveStart = isReversed ? max(clip.startTime, clip.endTime - visibleTo) : clip.startTime + visibleFrom
                let waveEnd = isReversed ? clip.endTime - visibleFrom : min(clip.endTime, clip.startTime + visibleTo)
                let hasSound = clip.hasAudio && !clip.isMuted && !clip.isStill
                // サムネイルの下部に重ねる。波形が読めるように、下へ向かって暗くする
                ZStack {
                    if hasSound {
                        LinearGradient(colors: [Color.black.opacity(0), Color.black.opacity(0.6)],
                                       startPoint: .top, endPoint: .bottom)
                    }
                    if hasSound && item.visibleWidth >= 4 && waveEnd > waveStart {
                        // 高さには出力と同じく、そろえたゲイン × クリップの音量(volume)を掛ける
                        TimelineWaveformStrip(url: clip.url,
                                              sourceStart: waveStart,
                                              sourceEnd: waveEnd,
                                              color: TimelineMetrics.splitAudioColor,
                                              centered: true,
                                              gain: clip.audio.gain * clip.audio.volume,
                                              reversed: isReversed)
                            .padding(.vertical, 2)
                    }
                }
                .frame(width: max(0, item.visibleWidth - 1), height: height)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                .offset(x: item.visibleX)
            }
        }
        // 左端を基準にする(中央寄せだと、中身の幅の分だけ波形全体が横にずれていた)。
        // 映像のクリップ(TimelineView.videoTrack)と同じく、x はタイムラインの左端からの位置
        .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .topLeading)
        .allowsHitTesting(false)
    }
}
