import SwiftUI
import UIKit
import AVFoundation
import ImageIO

// =====================================================================
// プレビューの上に重ねる透明なレイヤー。
// 選択中のテキスト(ステッカー・モザイク)/オーバーレイに点線の枠を出し、
//   ドラッグ   → 中心位置(枠の上で。映像の中央から 8 pt 以内は吸い付き、細い線で示す)
//   ピンチ     → 大きさ(テキスト: scale / オーバーレイ: 枠の幅、縦横比を保つ)
//   回転       → 角度(6° 未満は無視。0 / ±90 / 180 の 4° 以内は吸い付く)
// を直接変えられる。ピンチと回転は選択中ならプレビューのどこで始めてもよい(小さな部品でもつまめる)。
// 履歴はジェスチャーの開始時に 1 回だけ記録し、書き込みは 1 秒間に 30 回まで(最後の値は必ず書く)。
// 点線の枠の部分だけがタッチを受け取り、それ以外はプレビューのタップ(再生/停止)に通す。
// キーフレームのある部品は、枠を再生位置の配置(描画と同じ補間値)で出し、
// ジェスチャーの結果は基本の値ではなく、ジェスチャーを始めた時刻のキーフレームに書く(KeyframeEditing)。
//
// 第4弾の追加モード:
//   maskTarget    → マスクパネルを開いている間、マスクの形を点線で出し、
//                   ドラッグで中心 / ピンチで大きさ / 回転で角度を変える
//   rectSelection → トラッキングの対象を囲む四角をドラッグで描く(完了時に正規化矩形を返す)
//
// 1.5 の追加:
//   onSelect を渡すと、プレビューのタップで「今の時刻に表示中」のテキスト・ステッカー・
//   オーバーレイを上にあるものから当たり判定して選ぶ。何も無い所のタップは、
//   選択中なら選択を外し、未選択なら再生/停止する。
//   onEditSelected を渡すと、選択中のテキスト(ステッカー・モザイク)の枠のタップで編集を開く。
//   縦長(9:16 前後)の映像では、テキスト・オーバーレイをドラッグしている間だけ
//   TikTok・リールのボタンや説明文に隠れる範囲(VerticalSafeArea)を薄く重ね、その境目に吸い付ける。
//   player を渡すと、ドラッグ・ピンチ・回転の間 player.beginInteraction() / endInteraction() で
//   合成の作り直しを止める(その間は映像が古いままなので、点線の枠に半透明の代わりの絵を描いて動きを見せる)。
//   初回だけ「ドラッグで移動・2本指で拡大/回転」の案内を出す。
// 座標: このビューはアスペクトフィット後の映像の表示領域にぴったり重なる前提
//   (NormalizedPoint / NormalizedRect は左上原点の 0...1)。
// =====================================================================

/// マスクの中心をプレビュー上で動かす対象
enum PreviewMaskTarget: Equatable {
    case clip(UUID)
    case overlay(UUID)
}

/// 四角の範囲選択(トラッキングの対象を囲む)。完了時にキャンバス正規化座標(左上原点)で返す
struct PreviewRectSelection {
    let onComplete: (NormalizedRect) -> Void
}

/// キーフレームのある部品のジェスチャー開始時の状態。
/// time はキーを書く時刻(部品の開始からの相対秒)、value はその時刻の補間値、keyframes は開始時の列
struct PreviewKeyedStart {
    var time: Double
    var value: KeyframeInterpolator.Value
    var keyframes: [Keyframe]
}

/// ジェスチャー中の状態(再描画を起こさないよう class で持つ)
final class PreviewGestureSession {
    var isActive = false
    var dragActive = false
    var magnifyActive = false
    var rotateActive = false
    /// player.beginInteraction() を呼んで、まだ endInteraction() していない
    var interactionOpen = false

    // ジェスチャー開始時(または別のジェスチャーが終わった時)の値。キーフレームがあれば再生位置の補間値
    var startCenter = NormalizedPoint.center
    var startScale = 1.0
    var startRotation = 0.0
    var startFrame = NormalizedRect.full
    // モザイクの幅・高さ(キーフレームのあるモザイクは、ピンチでこちらを変える)
    var startWidthRatio = 0.3
    var startHeightRatio = 0.22
    // マスク用(短辺比率)
    var startMaskWidth = 0.6
    var startMaskHeight = 0.6
    /// キーフレームのある部品なら、キーを書く時刻と開始時の列(無ければ nil = 基本の値に書く)
    var keyed: PreviewKeyedStart? = nil
    /// 2 本指の回転が 6° を超えて「本当に回している」と分かったか(それまでは無視する)
    var rotateUnlocked = false
    /// いま吸い付いている角度(nil = 吸い付いていない)。吸い付いた瞬間だけ振動させるために持つ
    var snappedRotation: Double? = nil
    /// 縦動画の隠れやすい範囲の境目に吸い付いているか
    var safeEdgeSnapped = false

    // ジェスチャーの生の値と、その基準(別のジェスチャーが終わったときに合わせ直す)
    var rawDrag = CGSize.zero
    var rawMagnify: CGFloat = 1
    var rawRotate = 0.0
    var baseDrag = CGSize.zero
    var baseMagnify: CGFloat = 1
    var baseRotate = 0.0

    var lastWrite: CFAbsoluteTime = 0

    var effectiveDrag: CGSize {
        CGSize(width: rawDrag.width - baseDrag.width, height: rawDrag.height - baseDrag.height)
    }
    var effectiveMagnify: CGFloat { rawMagnify / max(baseMagnify, 0.001) }
    var effectiveRotate: Double { rawRotate - baseRotate }
    var anyActive: Bool { dragActive || magnifyActive || rotateActive }

    func resetFlags() {
        dragActive = false
        magnifyActive = false
        rotateActive = false
    }

    func resetDeltas() {
        rawDrag = .zero
        rawMagnify = 1
        rawRotate = 0
        baseDrag = .zero
        baseMagnify = 1
        baseRotate = 0
    }

    /// 生の値を基準にして、以後の変化を 0 からにする
    func rebase() {
        baseDrag = rawDrag
        baseMagnify = rawMagnify
        baseRotate = rawRotate
    }
}

struct PreviewGestureOverlay: View {
    let project: EditorProject
    let history: EditorHistory
    let selection: EditorSelection?
    /// この字幕だけのデザインを変更しているときに限り指定する。
    let individualCaptionID: UUID?
    /// 設定するとマスクの中心・大きさ・角度をプレビュー上で操作するモードになる
    var maskTarget: PreviewMaskTarget? = nil
    /// 設定すると四角の範囲選択モードになる(通常の枠は出さない)
    var rectSelection: PreviewRectSelection? = nil
    /// 渡すとジェスチャーの間 beginInteraction() / endInteraction() で合成の作り直しを止め、
    /// タップの当たり判定に再生位置を使う
    var player: PlayerController? = nil
    /// 渡すとプレビューのタップで選択を変える(nil を渡されたら選択解除)。
    /// nil のままならタップは下(プレビューの再生/停止)に通す
    var onSelect: ((EditorSelection?) -> Void)? = nil
    /// 選択中のテキスト(ステッカー・モザイク)・字幕の枠をタップしたときに呼ぶ(文字の編集を開く)
    var onEditSelected: ((EditorSelection) -> Void)? = nil
    /// 選択中のテキスト・ステッカーの枠の「×」を押したときに呼ぶ(その部品を消す)。nil なら「×」を出さない
    var onDeleteSelected: ((EditorSelection) -> Void)? = nil
    /// テキスト・オーバーレイのキーフレームのパネルを開いている。指で動かした位置・大きさ・角度は再生位置のキーだけに書き、
    /// キーが無ければ最初のキーを作る(KeyframeEditing.applying の perKey)
    var keyframeMode: Bool = false

    @State private var session = PreviewGestureSession()
    /// 範囲選択中の四角(ビュー座標)
    @State private var dragRect: CGRect? = nil
    /// 選択中のオーバーレイの代わりの絵(ドラッグ中に半透明で出す)
    @State private var proxyImage: UIImage? = nil
    // モザイクの四隅のハンドル・回転のつまみ(ドラッグの始まりの状態)
    @State private var mosaicHandleStart: MosaicHandleStart? = nil
    @State private var mosaicKnobStart: MosaicHandleStart? = nil
    /// テキスト・ステッカーの大きさのつまみ(右下)をドラッグし始めたときの値
    @State private var textScaleStart: TextScaleStart? = nil
    /// 字幕のドラッグを始めたときの、字幕のかたまりの中心(0〜1)。この字幕だけ置き場所を決めた字幕を動かすときに使う
    @State private var captionDragStart: NormalizedPoint? = nil
    /// 字幕全部をずらすドラッグを始めたときの、ずれと枠(ふつうはこちら)
    @State private var captionShiftStart: CaptionShiftStart? = nil
    /// 字幕の大きさを 2 本指で変え始めたときの文字サイズ
    @State private var captionPinchStart: CGFloat? = nil
    /// 拡大開始時の対象を固定する。指を動かす途中で再生位置が変わっても別の字幕に書かない。
    @State private var captionResizeID: UUID? = nil
    /// 字幕の右下のつまみで大きさを変え始めたときの文字サイズと、中心から角への矢印
    @State private var captionKnobStart: CaptionKnobStart? = nil
    /// マスクの四隅の●をドラッグし始めたときの中心と幅・高さ(短辺比)
    @State private var maskHandleStart: (center: NormalizedPoint, width: Double, height: Double)? = nil
    @State private var maskKnobActive = false
    /// ダブルタップで「枠の中の映す範囲を動かす」モードにしているオーバーレイ
    @State private var contentModeID: UUID? = nil
    /// 映す範囲を動かし始めたときの値と、そこからのドラッグ・ピンチ
    @State private var contentStart: (center: NormalizedPoint, zoom: Double)? = nil
    @State private var contentDrag: CGSize = .zero
    @State private var contentMag: CGFloat = 1
    @State private var contentDragging = false
    @State private var contentPinching = false
    /// テキスト/オーバーレイの枠のドラッグが続いている間 true(キャンセル時も自動で false に戻る)
    @GestureState private var gestureLive = false
    /// プレビュー全体のピンチ・回転が続いている間 true(同上)
    @GestureState private var previewPinchLive = false
    /// モザイク・マスクの四隅の●・回転のつまみのドラッグが続いている間 true(システムに取り消されても false に戻る)
    @GestureState private var handleLive = false
    /// ドラッグ中、中心が映像の中央に吸い付いているか(x = 縦線、y = 横線を出す)
    @State private var snapGuide: (x: Bool, y: Bool) = (false, false)
    /// ドラッグ中の中心が、縦動画で隠れやすい範囲に入っているか
    @State private var safeAreaWarning = false
    /// 「ドラッグで移動・2本指で拡大/回転」の案内を出し終えたか(初回だけ出す)
    @AppStorage("ux15.previewGestureCoachShown") private var coachShown = false
    /// 「ドラッグで字幕全部を移動・2本指で大きさ」の案内を出し終えたか(初回だけ出す)
    @AppStorage("ux19.captionGestureCoachShown") private var captionCoachShown = false

    /// 1 秒間に 30 回まで
    private static let minWriteInterval: CFAbsoluteTime = 1.0 / 30.0
    /// 点線の枠の隅に出す印の大きさ(14 pt 以上)
    private static let badgeIconSize: CGFloat = 14
    /// 2 本指の回転はこの角度(度)未満なら無視する(ピンチのつもりで傾かないように)
    private static let rotationDeadZone = 6.0
    /// 0 / ±90 / 180 からこの角度(度)以内なら吸い付く
    private static let rotationSnap = 4.0
    /// 中心が映像の中央からこの距離(pt)以内なら吸い付く
    private static let centerSnapDistance: CGFloat = 8

    /// 枠のドラッグかプレビュー全体のピンチ・回転が続いている
    private var isGestureLive: Bool { gestureLive || previewPinchLive }

    /// 選択中のテキスト/オーバーレイをプレビューのどこでもピンチ・回転できる状態か
    private var hasPinchTarget: Bool {
        rectSelection == nil && maskTarget == nil && !isContentMode
            && (selection?.textID != nil || selection?.overlayID != nil)
    }

    /// 選択中のオーバーレイの映す範囲を動かしている(ダブルタップ)
    private var isContentMode: Bool {
        contentModeID != nil && contentModeID == selection?.overlayID
    }

    /// モザイクの四隅の●・回転のつまみをドラッグ中(この間はプレビュー全体のピンチ・回転を受けない。
    /// ●に置いた指から始まった 2 本指が、幅・高さと scale・角度を同時に書かないように)
    private var mosaicHandleActive: Bool {
        mosaicHandleStart != nil || mosaicKnobStart != nil || textScaleStart != nil
    }

    /// 選択中の字幕の大きさ(字幕全部)を、プレビューのどこで始めた 2 本指でも変えられる状態か
    private var hasCaptionPinchTarget: Bool {
        guard rectSelection == nil, maskTarget == nil, selection?.subtitleID != nil else { return false }
        // 字幕が映っていない所では受けない(前は何も出ていないのに、2 本指で字幕の大きさだけが変わっていた)
        guard let time = player?.currentTime else { return true }
        if let individualCaptionID {
            return project.subtitles.contains {
                $0.id == individualCaptionID && time >= $0.start && time < $0.end
            }
        }
        return project.subtitles.contains { time >= $0.start && time < $0.end }
    }

    /// 個別デザインの操作中は選んだ字幕に固定する。
    /// 通常の字幕操作では従来どおり、いま映っている字幕を優先できる。
    private func captionFrameID(selected id: UUID) -> UUID {
        if let individualCaptionID { return individualCaptionID }
        guard let time = player?.currentTime else { return id }
        if let cue = project.subtitles.first(where: { $0.id == id }), time >= cue.start, time < cue.end {
            return id
        }
        return project.subtitles.first(where: { time >= $0.start && time < $0.end })?.id ?? id
    }

    init(project: EditorProject,
         history: EditorHistory,
         selection: EditorSelection?,
         individualCaptionID: UUID? = nil,
         maskTarget: PreviewMaskTarget? = nil,
         rectSelection: PreviewRectSelection? = nil,
         player: PlayerController? = nil,
         onSelect: ((EditorSelection?) -> Void)? = nil,
         onEditSelected: ((EditorSelection) -> Void)? = nil,
         onDeleteSelected: ((EditorSelection) -> Void)? = nil,
         keyframeMode: Bool = false) {
        self.project = project
        self.history = history
        self.selection = selection
        self.individualCaptionID = individualCaptionID
        self.maskTarget = maskTarget
        self.rectSelection = rectSelection
        self.player = player
        self.onSelect = onSelect
        self.onEditSelected = onEditSelected
        self.onDeleteSelected = onDeleteSelected
        self.keyframeMode = keyframeMode
    }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack(alignment: .topLeading) {
                if let rectSelection {
                    rectSelectionLayer(rectSelection, size: size)
                } else if let maskTarget {
                    maskLayer(maskTarget, size: size)
                } else {
                    if onSelect != nil {
                        tapCatcher(size: size)
                    }
                    if Self.isTallCanvas(size) {
                        let showsBands = showsSafeArea(size: size)
                        safeAreaBands(size: size)
                            .opacity(showsBands ? 1 : 0)
                            .animation(.easeOut(duration: 0.15), value: showsBands)
                    }
                    snapGuides(size: size)
                    if let id = selection?.textID, let binding = project.textClipBinding(id: id) {
                        textFrame(binding, size: size)
                    } else if let id = selection?.overlayID, let binding = project.overlayBinding(id: id) {
                        if contentModeID == id {
                            overlayContentFrame(binding, size: size)
                        } else {
                            overlayFrame(binding, size: size)
                        }
                    } else if let id = selection?.subtitleID,
                              let binding = project.subtitleBinding(id: captionFrameID(selected: id)) {
                        captionFrame(binding, size: size)
                    }
                    if showsCoachMark {
                        coachMark
                            .frame(width: size.width, height: size.height, alignment: .bottom)
                    } else if showsCaptionCoachMark {
                        captionCoachMark
                            .frame(width: size.width, height: size.height, alignment: .bottom)
                    }
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            // 選択中はプレビューのどこで始めてもピンチ・回転できる(枠の上で始めた分もここで受ける)
            .simultaneousGesture(previewPinchGesture(size: size).updating($previewPinchLive) { _, state, _ in
                state = true
            }, including: hasPinchTarget ? .all : .subviews)
            // 字幕を選んでいるときは、2 本指で字幕全部の大きさを変えられる
            .simultaneousGesture(captionPinchGesture().updating($previewPinchLive) { _, state, _ in
                state = true
            }, including: hasCaptionPinchTarget ? .all : .subviews)
        }
        .onChange(of: isGestureLive) { _, live in
            // ジェスチャーがキャンセルされて onEnded が来ない場合でも、作り直しの停止を必ず解く
            if !live {
                captionDragStart = nil
                captionShiftStart = nil
                captionPinchStart = nil
                captionKnobStart = nil
                captionResizeID = nil
                finishInteractionIfNeeded()
            }
        }
        .onChange(of: handleLive) { _, live in
            // ●・つまみのドラッグがシステム(コントロールセンター・着信など)に取り消されても、状態と作り直しの停止を戻す
            if !live {
                cancelHandlesIfNeeded()
            }
        }
        .onDisappear {
            cancelHandlesIfNeeded()
            finishInteractionIfNeeded()
        }
        .onChange(of: selection) { _, _ in
            // ほかの部品を選んだら、映す範囲を動かすモードは終わる
            contentModeID = nil
            contentStart = nil
        }
    }

    // MARK: - 合成の作り直しの停止(player.beginInteraction / endInteraction)

    private func openInteraction() {
        // 動かし始めたら案内は消す(字幕は字幕用の案内、それ以外はテキスト・オーバーレイ用の案内)
        if selection?.subtitleID != nil {
            if !captionCoachShown { captionCoachShown = true }
        } else if !coachShown {
            coachShown = true
        }
        guard !session.interactionOpen else { return }
        session.interactionOpen = true
        player?.beginInteraction()
    }

    private func closeInteraction() {
        guard session.interactionOpen else { return }
        session.interactionOpen = false
        player?.endInteraction()
    }

    /// 四隅の●・回転のつまみのドラッグが取り消されて onEnded が来なかったときの後始末
    /// (残ったままだと、そのあとの編集がプレビューに出ず、次に触ると古い開始値へ飛んでいた)
    private func cancelHandlesIfNeeded() {
        guard mosaicHandleStart != nil || mosaicKnobStart != nil || maskHandleStart != nil || maskKnobActive
                || textScaleStart != nil else { return }
        textScaleStart = nil
        mosaicHandleStart = nil
        mosaicKnobStart = nil
        maskHandleStart = nil
        maskKnobActive = false
        closeInteraction()
    }

    /// 開始値・差分はそのまま残す(この後に onEnded が来ても正しい値で書ける)
    private func finishInteractionIfNeeded() {
        guard session.isActive || session.interactionOpen else { return }
        session.resetFlags()
        session.isActive = false
        clearSnapGuides()
        closeInteraction()
    }

    // MARK: - 初回の案内

    private var showsCoachMark: Bool {
        guard !coachShown else { return false }
        return selection?.textID != nil || selection?.overlayID != nil
    }

    private var coachMark: some View {
        coachBubble(Text("ドラッグで移動・2本指で拡大/回転")) { coachShown = true }
    }

    /// 字幕の案内を出すか: 字幕を選んでいて、字幕が映っていて、その字幕が「この字幕だけ」の置き場所を持っていないとき
    /// (ドラッグ・ピンチが字幕全部に効くことは、やってみるまで分からないので、初回だけ知らせる)
    private var showsCaptionCoachMark: Bool {
        guard !captionCoachShown, hasCaptionPinchTarget, let id = selection?.subtitleID else { return false }
        let framed = captionFrameID(selected: id)
        guard individualCaptionID == nil,
        let cue = project.subtitles.first(where: { $0.id == framed }) else { return false }
        return cue.placement == nil && cue.individualStyle == nil
    }

    private var captionCoachMark: some View {
        coachBubble(Text("ドラッグで字幕全部を移動・2本指で大きさ")) { captionCoachShown = true }
    }

    /// 初回の案内の吹き出し。5 秒たったら done を呼んで消す
    private func coachBubble(_ text: Text, done: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "hand.draw")
                .font(.system(size: 15, weight: .semibold))
            text
                .font(.footnote.weight(.semibold))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.black.opacity(0.7), in: Capsule())
        .padding(.bottom, 12)
        .allowsHitTesting(false)
        .transition(.opacity)
        .task {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if Task.isCancelled { return }
            withAnimation(.easeOut(duration: 0.3)) {
                done()
            }
        }
    }

    // MARK: - タップで選択

    /// 全面でタップを受ける(ほぼ透明)。点線の枠はこの上にあるので枠のジェスチャーが優先される
    private func tapCatcher(size: CGSize) -> some View {
        Color.white.opacity(0.001)
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
            .onTapGesture { location in
                handleTap(at: location, size: size)
            }
    }

    private func handleTap(at location: CGPoint, size: CGSize) {
        guard let onSelect else { return }
        let time: Double = player?.currentTime ?? 0
        if let hit = hitTest(at: location, size: size, time: time) {
            if hit != selection {
                UISelectionFeedbackGenerator().selectionChanged()
                onSelect(hit)
            }
            return
        }
        // 何も無い所: 選択中なら外す、未選択なら再生/停止
        // 再生中のタップは必ず止める(選択中やパネル表示中は、タップしても止まらず流れ続けていた)。選択中なら選択も外す
        if player?.isPlaying == true {
            player?.pause()
            if selection != nil {
                onSelect(nil)
            }
            return
        }
        if selection != nil {
            onSelect(nil)
            return
        }
        player?.togglePlay()
    }

    /// 今の時刻に表示中のテキスト・ステッカー・オーバーレイを上から順に当たり判定する。
    /// 描画は オーバーレイ → テキスト の順で、どちらもトラック(段)の小さい順・同じ段なら開始の早い順に重ねる
    /// (CompositionBuilder.sortedOverlaysByLane / sortedByLane)。上に見えている方が選ばれるよう、その逆順に調べる
    private func hitTest(at point: CGPoint, size: CGSize, time: Double) -> EditorSelection? {
        guard size.width > 0, size.height > 0 else { return nil }

        // 字幕はいちばん上に描かれるので、先に調べる(1.12.116。それまでプレビューの字幕はタップで選べなかった)
        for cue in project.subtitles where time >= cue.start && time < cue.end {
            if let rect = captionRect(cue, size: size, time: time), Self.hit(point, rect: rect, rotation: 0) {
                return .subtitle(cue.id)
            }
        }

        let textLanes: [UUID: Int] = TimelineMetrics.textLanes(project.textClips)
        let indexedTexts: [(offset: Int, element: TextClip)] = Array(project.textClips.enumerated())
        let orderedTexts = indexedTexts.sorted { (a: (offset: Int, element: TextClip), b: (offset: Int, element: TextClip)) -> Bool in
            let laneA: Int = textLanes[a.element.id] ?? 0
            let laneB: Int = textLanes[b.element.id] ?? 0
            if laneA != laneB {
                return laneA < laneB
            }
            if a.element.start != b.element.start {
                return a.element.start < b.element.start
            }
            return a.offset < b.offset
        }
        for item in orderedTexts.reversed() where item.element.contains(timelineTime: time) {
            let clip = item.element
            let placed = Self.placedText(resolvingEdge(clip), at: time)
            let rect = Self.estimatedRect(for: placed, in: size, canvasSize: player?.renderSize)
            if Self.hit(point, rect: rect, rotation: placed.rotation) {
                return .text(clip.id)
            }
        }

        let overlayLanes: [UUID: Int] = TimelineMetrics.overlayLanes(project.overlays)
        let indexed: [(offset: Int, element: OverlayClip)] = Array(project.overlays.enumerated())
        let ordered = indexed.sorted { (a: (offset: Int, element: OverlayClip), b: (offset: Int, element: OverlayClip)) -> Bool in
            let laneA: Int = overlayLanes[a.element.id] ?? 0
            let laneB: Int = overlayLanes[b.element.id] ?? 0
            if laneA != laneB {
                return laneA < laneB
            }
            if a.element.start != b.element.start {
                return a.element.start < b.element.start
            }
            return a.offset < b.offset
        }
        for item in ordered.reversed() {
            let overlay = item.element
            guard overlay.contains(timelineTime: time) else { continue }
            guard overlay.effectiveOpacity(at: time) > 0.05 else { continue }
            let placed = Self.placedOverlayRect(overlay, at: time, in: size)
            if Self.hit(point, rect: placed.rect, rotation: placed.rotation) {
                return .overlay(overlay.id)
            }
        }
        return nil
    }

    /// 端に置いたテキストは、いまの比率・黒帯・文字の大きさで求めた位置に出ている
    private func resolvingEdge(_ clip: TextClip) -> TextClip {
        guard clip.edgeAnchor != nil, let canvas = player?.renderSize else { return clip }
        var resolved = clip
        resolved.center = TextRenderer.placedCenter(for: clip, canvasSize: canvas, documentary: project.documentary)
        return resolved
    }

    /// キーフレームを反映したテキスト(位置・大きさ・角度)
    private static func placedText(_ clip: TextClip, at time: Double) -> TextClip {
        guard !clip.keyframes.isEmpty else { return clip }
        let fallback = KeyframeInterpolator.Value(center: clip.center, scale: clip.scale,
                                                  rotation: clip.rotation, opacity: clip.opacity)
        let local: Double = time - clip.start
        let value = KeyframeInterpolator.value(at: local, keyframes: clip.keyframes, fallback: fallback)
        var placed = clip
        placed.center = value.center
        placed.scale = value.scale
        placed.rotation = value.rotation
        return placed
    }

    /// キーフレームを反映したオーバーレイの枠(ビュー座標)と角度
    private static func placedOverlayRect(_ overlay: OverlayClip, at time: Double, in size: CGSize) -> (rect: CGRect, rotation: Double) {
        let base = overlay.frame.rect(in: size)
        guard !overlay.keyframes.isEmpty else { return (base, overlay.rotation) }
        let fallback = KeyframeInterpolator.Value(center: NormalizedPoint(x: overlay.frame.midX, y: overlay.frame.midY),
                                                  scale: 1, rotation: overlay.rotation, opacity: overlay.opacity)
        let local: Double = time - overlay.start
        let value = KeyframeInterpolator.value(at: local, keyframes: overlay.keyframes, fallback: fallback)
        let center = value.center.point(in: size)
        let scale = CGFloat(max(0.01, value.scale))
        let w: CGFloat = base.width * scale
        let h: CGFloat = base.height * scale
        let rect = CGRect(x: center.x - w / 2, y: center.y - h / 2, width: w, height: h)
        return (rect, value.rotation)
    }

    /// 回転した矩形の当たり判定(小さい物も指で押せるよう最低 44 pt に広げる)
    private static func hit(_ point: CGPoint, rect: CGRect, rotation: Double) -> Bool {
        let halfW: CGFloat = max(rect.width, 44) / 2
        let halfH: CGFloat = max(rect.height, 44) / 2
        let dx: CGFloat = point.x - rect.midX
        let dy: CGFloat = point.y - rect.midY
        let angle: Double = -rotation * Double.pi / 180
        let cosA = CGFloat(cos(angle))
        let sinA = CGFloat(sin(angle))
        let lx: CGFloat = dx * cosA - dy * sinA
        let ly: CGFloat = dx * sinA + dy * cosA
        return abs(lx) <= halfW && abs(ly) <= halfH
    }

    // MARK: - 範囲選択(トラッキング)

    private static func rect(from a: CGPoint, to b: CGPoint, in size: CGSize) -> CGRect {
        let x0 = min(max(min(a.x, b.x), 0), size.width)
        let x1 = min(max(max(a.x, b.x), 0), size.width)
        let y0 = min(max(min(a.y, b.y), 0), size.height)
        let y1 = min(max(max(a.y, b.y), 0), size.height)
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    private func rectSelectionLayer(_ selectionMode: PreviewRectSelection, size: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            // 全面でタッチを受ける(ほぼ透明)
            Color.white.opacity(0.001)

            if let r = dragRect {
                Rectangle()
                    .fill(VM.Palette.accent.opacity(0.15))
                    .overlay { Rectangle().stroke(VM.Palette.accent, lineWidth: 2) }
                    .frame(width: max(r.width, 1), height: max(r.height, 1))
                    .offset(x: r.minX, y: r.minY)
                    .allowsHitTesting(false)
            }

            Text("追いかけたい対象を囲むようにドラッグ")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.black.opacity(0.6), in: Capsule())
                .padding(8)
                .allowsHitTesting(false)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 3, coordinateSpace: .local)
                .onChanged { value in
                    dragRect = Self.rect(from: value.startLocation, to: value.location, in: size)
                }
                .onEnded { value in
                    let r = Self.rect(from: value.startLocation, to: value.location, in: size)
                    dragRect = nil
                    guard r.width >= 8, r.height >= 8, size.width > 0, size.height > 0 else { return }
                    let normalized = NormalizedRect(x: Double(r.minX / size.width),
                                                    y: Double(r.minY / size.height),
                                                    width: Double(r.width / size.width),
                                                    height: Double(r.height / size.height)).clamped()
                    selectionMode.onComplete(normalized)
                }
        )
    }

    // MARK: - マスク

    @ViewBuilder
    private func maskLayer(_ target: PreviewMaskTarget, size: CGSize) -> some View {
        switch target {
        case .clip(let id):
            if let clipBinding = project.clipBinding(id: id) {
                let maskBinding = Binding<MaskSettings>(
                    get: { clipBinding.wrappedValue.mask },
                    set: { newValue in
                        var clip = clipBinding.wrappedValue
                        clip.mask = newValue
                        clipBinding.wrappedValue = clip
                    }
                )
                maskFrame(maskBinding, container: CGRect(origin: .zero, size: size))
            }
        case .overlay(let id):
            if let overlayBinding = project.overlayBinding(id: id) {
                let maskBinding = Binding<MaskSettings>(
                    get: { overlayBinding.wrappedValue.mask },
                    set: { newValue in
                        var overlay = overlayBinding.wrappedValue
                        overlay.mask = newValue
                        overlayBinding.wrappedValue = overlay
                    }
                )
                // オーバーレイのマスクはそのオーバーレイの枠の中で考える(キーフレームがあれば再生位置の枠)。
                // マスクは枠と一緒に回る(OverlayRenderer: 切り抜いてからオーバーレイごと回す)ので、点線も枠の中心まわりに回す
                let overlay = overlayBinding.wrappedValue
                let placed = Self.placedOverlayRect(overlay, at: frameTime(for: overlay.keyframes), in: size)
                let container = placed.rect
                maskFrame(maskBinding, container: container, frameRotation: placed.rotation)
                    .rotationEffect(.degrees(placed.rotation),
                                    anchor: UnitPoint(x: container.midX / max(size.width, 1),
                                                      y: container.midY / max(size.height, 1)))
            }
        }
    }

    /// マスクの点線の大きさ(ビュー座標)。直線・帯は横長のバーで表す
    private static func maskFrameSize(_ mask: MaskSettings, short: CGFloat) -> CGSize {
        switch mask.shape {
        case .linear:
            return CGSize(width: short * 1.6, height: 10)
        case .mirror:
            return CGSize(width: short * 1.6, height: max(CGFloat(mask.height) * short, 10))
        default:
            return CGSize(width: max(CGFloat(mask.width) * short, 24),
                          height: max(CGFloat(mask.height) * short, 24))
        }
    }

    /// マスクの形の点線(container はマスク座標の基準になる矩形、ビュー座標)。
    /// frameRotation: 回したオーバーレイの傾き(点線はこの外で回す。指の動きはここで戻す)
    @ViewBuilder
    private func maskFrame(_ binding: Binding<MaskSettings>, container: CGRect, frameRotation: Double = 0) -> some View {
        let mask = binding.wrappedValue
        if mask.shape != .none {
            let short = max(min(container.width, container.height), 1)
            let center = CGPoint(x: container.minX + CGFloat(mask.center.x) * container.width,
                                 y: container.minY + CGFloat(mask.center.y) * container.height)
            let frameSize = Self.maskFrameSize(mask, short: short)
            // 直線・細い帯は見た目の高さが 10pt ほどしか無く、指でつかみにくいので、触れる範囲だけ 44pt まで広げる
            let hitPad: CGFloat = max(0, (44 - frameSize.height) / 2)
            maskShapeView(mask, size: frameSize, short: short)
                .frame(width: frameSize.width, height: frameSize.height)
                .contentShape(Rectangle().inset(by: -hitPad))
                // モザイクと同じ: 四隅の●で大きさ、上のつまみで回転(枠と一緒に回る)
                .overlay {
                    maskHandles(binding, frame: frameSize, short: short, container: container, frameRotation: frameRotation)
                }
                .gesture(maskGesture(binding, container: container, frameRotation: frameRotation).updating($gestureLive) { _, state, _ in
                    state = true
                })
                .rotationEffect(.degrees(mask.rotation))
                .position(center)
        }
    }

    private var maskBadge: some View {
        Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
            .font(.system(size: Self.badgeIconSize, weight: .bold))
            .foregroundStyle(.black)
            .padding(4)
            .background(Color.white.opacity(0.9), in: Circle())
    }

    @ViewBuilder
    private func maskShapeView(_ mask: MaskSettings, size: CGSize, short: CGFloat) -> some View {
        let style = StrokeStyle(lineWidth: 1.5, dash: [6, 4])
        let tint = Color.white.opacity(0.9)
        switch mask.shape {
        case .circle:
            Ellipse()
                .stroke(style: style)
                .foregroundStyle(tint)
                .background { Ellipse().fill(Color.white.opacity(0.001)) }
                .overlay { maskBadge }
        case .roundedRectangle:
            RoundedRectangle(cornerRadius: min(CGFloat(mask.cornerRadius) * short, min(size.width, size.height) / 2))
                .stroke(style: style)
                .foregroundStyle(tint)
                .background { Color.white.opacity(0.001) }
                .overlay { maskBadge }
        case .linear:
            Rectangle()
                .fill(Color.white.opacity(0.35))
                .overlay { maskBadge }
        default:
            Rectangle()
                .stroke(style: style)
                .foregroundStyle(tint)
                .background { Color.white.opacity(0.001) }
                .overlay { maskBadge }
        }
    }

    /// マスクの枠に重ねるハンドル。四角・角丸・楕円は四隅の●で幅・高さ、どの形も上のつまみで回転
    private func maskHandles(_ binding: Binding<MaskSettings>, frame: CGSize, short: CGFloat,
                             container: CGRect, frameRotation: Double = 0) -> some View {
        let mask = binding.wrappedValue
        let knobDistance: CGFloat = 30
        let showsCorners = mask.shape != .linear && mask.shape != .mirror
        return ZStack {
            VStack(spacing: 0) {
                ZStack {
                    Circle().fill(Color.white)
                        .frame(width: 28, height: 28)
                        .shadow(color: Color.black.opacity(0.5), radius: 2)
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.black)
                }
                Rectangle()
                    .fill(Color.white.opacity(0.9))
                    .frame(width: 1.5, height: knobDistance - 14)
            }
            .frame(width: 44, height: 44 + knobDistance, alignment: .top)
            .contentShape(Rectangle())
            .offset(y: -frame.height / 2 - knobDistance - 8)
            .gesture(maskKnobGesture(binding, frame: frame, knobDistance: knobDistance + 8, frameRotation: frameRotation)
                .updating($handleLive) { _, state, _ in state = true })

            if maskKnobActive {
                Text(verbatim: "\(Int(mask.rotation.rounded()))°")
                    .font(.system(size: 13, weight: .bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.black.opacity(0.7), in: Capsule())
                    .rotationEffect(.degrees(-mask.rotation))
                    .offset(y: -frame.height / 2 - knobDistance - 48)
                    .allowsHitTesting(false)
            }

            if showsCorners {
                ForEach(MosaicCorner.allCases, id: \.self) { corner in
                    Circle()
                        .fill(Color.white)
                        .frame(width: 18, height: 18)
                        .overlay(Circle().stroke(Color.black.opacity(0.6), lineWidth: 1))
                        .shadow(color: Color.black.opacity(0.5), radius: 2)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                        .offset(x: corner.sx * frame.width / 2, y: corner.sy * frame.height / 2)
                        .gesture(maskCornerGesture(binding, corner: corner, short: short, container: container,
                                                   frameRotation: frameRotation)
                            .updating($handleLive) { _, state, _ in state = true })
                }
            }
        }
    }

    /// 四隅の●: 向かいの角を動かさずに幅・高さを変える(モザイクと同じ計算。大きさは短辺比、中心は container 比)
    private func maskCornerGesture(_ binding: Binding<MaskSettings>, corner: MosaicCorner, short: CGFloat,
                                   container: CGRect, frameRotation: Double = 0) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { value in
                var mask = binding.wrappedValue
                if maskHandleStart == nil {
                    history.record(project)
                    openInteraction()
                    maskHandleStart = (mask.center, mask.width, mask.height)
                }
                guard let start = maskHandleStart else { return }
                // 指の動きを、マスクの向きに合わせた軸(枠の縦横)へ直す(回したオーバーレイでは、その傾きも足す)
                let r = CGFloat((mask.rotation + frameRotation) * Double.pi / 180)
                // 中心のずれはオーバーレイの枠の向きで書くので、マスクの角度だけで戻す
                let rm = CGFloat(mask.rotation * Double.pi / 180)
                let dx = value.translation.width
                let dy = value.translation.height
                let lx = dx * cos(r) + dy * sin(r)
                let ly = -dx * sin(r) + dy * cos(r)
                let w0 = CGFloat(start.width) * short
                let h0 = CGFloat(start.height) * short
                let minSide: CGFloat = 24
                let w = max(minSide, w0 + corner.sx * lx)
                let h = max(minSide, h0 + corner.sy * ly)
                // 向かいの角を動かさない: 中心を枠の軸で (Δw/2, Δh/2) ずらし、画面の向きに戻す
                let sx = corner.sx * (w - w0) / 2
                let sy = corner.sy * (h - h0) / 2
                let shiftX = sx * cos(rm) - sy * sin(rm)
                let shiftY = sx * sin(rm) + sy * cos(rm)
                let base = max(short, 1)
                mask.width = min(max(Double(w / base), 0.05), 3)
                mask.height = min(max(Double(h / base), 0.05), 3)
                mask.center = NormalizedPoint(x: min(max(start.center.x + Double(shiftX / max(container.width, 1)), -0.25), 1.25),
                                              y: min(max(start.center.y + Double(shiftY / max(container.height, 1)), -0.25), 1.25))
                binding.wrappedValue = mask
            }
            .onEnded { _ in
                maskHandleStart = nil
                closeInteraction()
            }
    }

    /// 上のつまみ: 中心のまわりに回す(0° / 90° / 180° の近くは吸い付く)
    private func maskKnobGesture(_ binding: Binding<MaskSettings>, frame: CGSize, knobDistance: CGFloat,
                                 frameRotation: Double = 0) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { value in
                var mask = binding.wrappedValue
                if !maskKnobActive {
                    history.record(project)
                    openInteraction()
                    maskKnobActive = true
                    session.startRotation = mask.rotation
                }
                // 画面の上でのつまみの向き(回したオーバーレイでは、その傾きも足す。角度は最後に戻す)
                let r0 = CGFloat((session.startRotation + frameRotation) * Double.pi / 180)
                let length = frame.height / 2 + knobDistance
                let knob = CGPoint(x: length * sin(r0), y: -length * cos(r0))
                let v = CGPoint(x: knob.x + value.translation.width, y: knob.y + value.translation.height)
                var degrees = atan2(Double(v.y), Double(v.x)) * 180 / Double.pi + 90
                if degrees > 180 { degrees -= 360 }
                if degrees < -180 { degrees += 360 }
                for snap in [-180.0, -90.0, 0.0, 90.0, 180.0] where abs(degrees - snap) < 4 {
                    degrees = snap == 180 ? -180 : snap
                }
                degrees -= frameRotation
                if degrees > 180 { degrees -= 360 }
                if degrees < -180 { degrees += 360 }
                mask.rotation = degrees
                binding.wrappedValue = mask
            }
            .onEnded { _ in
                maskKnobActive = false
                closeInteraction()
            }
    }

    private func beginIfNeeded(mask: MaskSettings) {
        guard !session.isActive else { return }
        history.record(project)
        session.startCenter = mask.center
        session.startMaskWidth = mask.width
        session.startMaskHeight = mask.height
        session.startRotation = mask.rotation
        session.resetDeltas()
        session.resetFlags()
        session.lastWrite = 0
        session.isActive = true
        openInteraction()
    }

    private func endGesture(mask: MaskSettings, cleanup: () -> Void) {
        session.startCenter = mask.center
        session.startMaskWidth = mask.width
        session.startMaskHeight = mask.height
        session.startRotation = mask.rotation
        session.rebase()
        cleanup()
        if !session.anyActive {
            session.isActive = false
            closeInteraction()
        }
    }

    private func applyMask(_ binding: Binding<MaskSettings>, container: CGRect, force: Bool,
                           frameRotation: Double = 0) {
        let now = CFAbsoluteTimeGetCurrent()
        if !force, now - session.lastWrite < Self.minWriteInterval { return }
        session.lastWrite = now

        var mask = binding.wrappedValue
        // 指の動き(画面の向き)を、回したオーバーレイの枠の向きに戻してから枠の比率にする
        let d = session.effectiveDrag
        let fr = frameRotation * Double.pi / 180
        let dw = Double(d.width)
        let dh = Double(d.height)
        let lx = dw * cos(fr) + dh * sin(fr)
        let ly = -dw * sin(fr) + dh * cos(fr)
        let cx = session.startCenter.x + lx / Double(max(container.width, 1))
        let cy = session.startCenter.y + ly / Double(max(container.height, 1))
        mask.center = NormalizedPoint(x: min(max(cx, -0.25), 1.25), y: min(max(cy, -0.25), 1.25))
        let m = Double(session.effectiveMagnify)
        mask.width = min(max(session.startMaskWidth * m, 0.05), 3)
        mask.height = min(max(session.startMaskHeight * m, 0.05), 3)
        var rotation = (session.startRotation + session.effectiveRotate).truncatingRemainder(dividingBy: 360)
        if rotation > 180 { rotation -= 360 }
        if rotation < -180 { rotation += 360 }
        mask.rotation = rotation
        binding.wrappedValue = mask
    }

    private func maskGesture(_ binding: Binding<MaskSettings>, container: CGRect,
                             frameRotation: Double = 0) -> some Gesture {
        let drag = DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .onChanged { value in
                beginIfNeeded(mask: binding.wrappedValue)
                session.dragActive = true
                session.rawDrag = value.translation
                applyMask(binding, container: container, force: false, frameRotation: frameRotation)
            }
            .onEnded { _ in
                applyMask(binding, container: container, force: true, frameRotation: frameRotation)
                endGesture(mask: binding.wrappedValue) {
                    session.rawDrag = .zero
                    session.baseDrag = .zero
                    session.dragActive = false
                }
            }

        let magnify = MagnifyGesture()
            .onChanged { value in
                beginIfNeeded(mask: binding.wrappedValue)
                session.magnifyActive = true
                session.rawMagnify = value.magnification
                applyMask(binding, container: container, force: false, frameRotation: frameRotation)
            }
            .onEnded { _ in
                applyMask(binding, container: container, force: true, frameRotation: frameRotation)
                endGesture(mask: binding.wrappedValue) {
                    session.rawMagnify = 1
                    session.baseMagnify = 1
                    session.magnifyActive = false
                }
            }

        let rotate = RotateGesture()
            .onChanged { value in
                beginIfNeeded(mask: binding.wrappedValue)
                session.rotateActive = true
                session.rawRotate = value.rotation.degrees
                applyMask(binding, container: container, force: false, frameRotation: frameRotation)
            }
            .onEnded { _ in
                applyMask(binding, container: container, force: true, frameRotation: frameRotation)
                endGesture(mask: binding.wrappedValue) {
                    session.rawRotate = 0
                    session.baseRotate = 0
                    session.rotateActive = false
                }
            }

        return drag.simultaneously(with: magnify).simultaneously(with: rotate)
    }

    // MARK: - 枠

    /// テキストの表示範囲のおおよその推定(描画はエンジン側なので近似)
    static func estimatedRect(for clip: TextClip, in size: CGSize, canvasSize: CGSize? = nil) -> CGRect {
        // モザイクは実際の範囲(clip はキーフレーム反映済みなので、キーフレームを外して計算する)
        if let mosaic = clip.mosaic {
            let w: CGFloat = size.width * CGFloat(clip.widthRatio) * CGFloat(clip.scale)
            let h: CGFloat = size.height * CGFloat(mosaic.heightRatio) * CGFloat(clip.scale)
            let c = clip.center.point(in: size)
            return CGRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h)
        }
        // テキストは実際に描く文字のかたまりの大きさで枠と当たり判定を出す(横書き・縦書き・曲げた文字・端のテキスト)。
        // 折り返し幅いっぱいの推定だと、短い文字でも枠が画面幅の 80% になり、近くのステッカーを選べなくなる。
        // clip はキーフレーム反映済みなので、大きさ(scale)もいまの値。ステッカーは下の推定を使う(blockSize は nil)
        if clip.vectorSticker == nil, let canvasSize, canvasSize.width > 0, canvasSize.height > 0,
           let block = TextRenderer.blockSize(for: clip, canvasSize: canvasSize) {
            let w = block.width * size.width / canvasSize.width * CGFloat(clip.scale)
            let h = block.height * size.height / canvasSize.height * CGFloat(clip.scale)
            let c = clip.center.point(in: size)
            return CGRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h)
        }
        let short = min(size.width, size.height)
        let fontPx = CGFloat(clip.style.sizeRatio) * short
        let lineCount = max(1, clip.text.split(separator: "\n", omittingEmptySubsequences: false).count)
        let lines = CGFloat(lineCount)
        var w: CGFloat
        var h: CGFloat
        if let kind = clip.vectorSticker {
            // 動くステッカー: 描画と同じ大きさ(高さ = 文字サイズ × 1.25、横は種類ごとの比率)
            h = fontPx * CGFloat(VectorStickerRenderer.boxScale)
            w = h * CGFloat(kind.aspect)
        } else if clip.isSticker {
            w = fontPx * 1.25
            h = fontPx * 1.25
        } else if clip.style.vertical {
            let charsPerLine = CGFloat(max(1, Int(ceil(Double(clip.text.count) / Double(lineCount)))))
            w = fontPx * CGFloat(clip.style.lineSpacing) * lines + fontPx * 0.4
            h = min(size.height, fontPx * charsPerLine * CGFloat(1 + max(0, clip.style.letterSpacing)) + fontPx * 0.4)
        } else {
            w = size.width * CGFloat(clip.widthRatio)
            h = fontPx * CGFloat(clip.style.lineSpacing) * lines + fontPx * 0.4
        }
        if clip.style.backgroundColorHex != nil {
            let pad = fontPx * CGFloat(clip.style.backgroundPadding) * 2
            w += pad
            h += pad
        }
        w *= CGFloat(clip.scale)
        h *= CGFloat(clip.scale)
        let c = clip.center.point(in: size)
        return CGRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h)
    }

    /// 点線の枠。ジェスチャー中は proxy(半透明の代わりの絵)を枠の中に出す
    private func dashedFrame<Proxy: View>(width: CGFloat, height: CGFloat, badge: String,
                                          @ViewBuilder proxy: () -> Proxy) -> some View {
        let w: CGFloat = max(width, 28)
        let h: CGFloat = max(height, 28)
        return ZStack {
            if isGestureLive {
                proxy()
                    .frame(width: w, height: h)
                    .allowsHitTesting(false)
            }
            RoundedRectangle(cornerRadius: 4)
                .stroke(style: StrokeStyle(lineWidth: isGestureLive ? 2 : 1.5, dash: [6, 4]))
                .foregroundStyle(Color.white.opacity(0.9))
                .shadow(color: Color.black.opacity(0.5), radius: 1)
        }
        .background(Color.white.opacity(0.001))
        .overlay(alignment: .topLeading) {
            Image(systemName: badge)
                .font(.system(size: Self.badgeIconSize, weight: .bold))
                .foregroundStyle(.black)
                .padding(5)
                .background(Color.white.opacity(0.9), in: Circle())
                .offset(x: -12, y: -12)
                .allowsHitTesting(false)
        }
        .frame(width: w, height: h)
        .contentShape(Rectangle())
    }

    /// テキストの代わりの絵(実際の描画はエンジン側なので近似)
    private func textProxy(_ clip: TextClip, size: CGSize) -> some View {
        let short: CGFloat = min(size.width, size.height)
        let base: CGFloat = CGFloat(clip.style.sizeRatio) * short
        let fontPx: CGFloat = max(base * CGFloat(clip.scale), 6)
        let color: Color = Color(hex: clip.style.colorHex) ?? .white
        let font: Font
        if let name = clip.style.fontName {
            font = Font.custom(name, size: fontPx)
        } else {
            font = Font.system(size: fontPx, weight: clip.style.bold ? .bold : .regular)
        }
        var background: Color = .clear
        if let hex = clip.style.backgroundColorHex, let bg = Color(hex: hex) {
            background = bg.opacity(clip.style.backgroundOpacity)
        }
        return Text(TextRenderer.visibleText(of: clip))
            .font(font)
            .foregroundStyle(color)
            .multilineTextAlignment(.center)
            .minimumScaleFactor(0.3)
            .padding(2)
            .background(background, in: RoundedRectangle(cornerRadius: 4))
            .shadow(color: Color.black.opacity(0.6), radius: 2)
            .opacity(0.7)
    }

    /// オーバーレイの代わりの絵(素材のサムネイル。読み込み前は薄い四角)
    @ViewBuilder
    private func overlayProxy(_ overlay: OverlayClip) -> some View {
        if let image = proxyImage {
            Image(uiImage: image)
                .resizable()
                .aspectRatio(contentMode: overlay.fit == .fit ? .fit : .fill)
                .clipped()
                // 左右反転しているオーバーレイは、代わりの絵も同じ向きにする(動かしている間だけ逆向きに見えないように)
                .scaleEffect(x: overlay.flipHorizontal ? -1 : 1, y: 1)
                .opacity(0.6)
        } else {
            ZStack {
                Color.white.opacity(0.25)
                Image(systemName: overlay.isImage ? "photo" : "film")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.9))
            }
        }
    }

    private func textFrame(_ binding: Binding<TextClip>, size: CGSize) -> some View {
        let clip = binding.wrappedValue
        // キーフレームがあれば再生位置の配置(描画と同じ補間値)で枠を出す
        let placed = Self.placedText(resolvingEdge(clip), at: frameTime(for: clip.keyframes))
        let rect = Self.estimatedRect(for: placed, in: size, canvasSize: player?.renderSize)
        let frameSize = CGSize(width: max(rect.width, 28), height: max(rect.height, 28))
        return dashedFrame(width: rect.width, height: rect.height, badge: "arrow.up.and.down.and.arrow.left.and.right") {
            if let kind = placed.vectorSticker {
                VectorStickerPreview(kind: kind, colorHex: placed.style.colorHex, text: placed.text, animated: false)
                    .opacity(0.7)
            } else {
                textProxy(placed, size: size)
            }
        }
        .overlay {
            if clip.isMosaic {
                mosaicHandles(binding, placed: placed, size: size, frame: frameSize)
            }
        }
        // パネルの「±15°」などで回したときも、映像からはみ出さないようにする
        .onChange(of: clip.rotation) { _, _ in
            guard binding.wrappedValue.isMosaic else { return }
            var fitted = binding.wrappedValue
            fitted.keepMosaicInside(size)
            if fitted.scale != binding.wrappedValue.scale || fitted.center != binding.wrappedValue.center {
                binding.wrappedValue = fitted
            }
        }
        // 枠で受けるのはドラッグだけ(ピンチ・回転はプレビュー全体で受ける)
        .gesture(textDragGesture(binding, size: size).updating($gestureLive) { _, state, _ in
            state = true
        })
        // 選択中の枠のタップは下(再生/停止や選択解除)に通さず、文字の編集を開く
        .gesture(TapGesture().onEnded { onEditSelected?(.text(clip.id)) },
                 including: onSelect != nil ? .gesture : .none)
        // Text / sticker handles go on top of the frame AFTER its gestures, so the gesture mask above
        // (which can switch off gestures inside the frame) never reaches the handles' own tap / drag.
        .overlay {
            if !clip.isMosaic {
                textHandles(binding, size: size, frame: frameSize)
            }
        }
        .rotationEffect(.degrees(placed.rotation))
        .position(x: rect.midX, y: rect.midY)
    }

    private func overlayFrame(_ binding: Binding<OverlayClip>, size: CGSize) -> some View {
        let overlay = binding.wrappedValue
        // キーフレームがあれば再生位置の枠と角度(描画と同じ補間値)
        let placed = Self.placedOverlayRect(overlay, at: frameTime(for: overlay.keyframes), in: size)
        let rect = placed.rect
        return dashedFrame(width: rect.width, height: rect.height, badge: "arrow.up.and.down.and.arrow.left.and.right") {
            overlayProxy(overlay)
        }
        .gesture(overlayDragGesture(binding, size: size).updating($gestureLive) { _, state, _ in
            state = true
        })
        .gesture(TapGesture().onEnded { }, including: onSelect != nil ? .gesture : .none)
        // ダブルタップで、枠の中の映す範囲を動かすモードにする
        .simultaneousGesture(TapGesture(count: 2).onEnded { enterContentMode(binding) })
        // テキスト・ステッカーの枠と同じ「×」(写真・GIF・貼り付けた画像もプレビューから消せるように)
        .overlay {
            overlayDeleteHandle(overlay.id, rect: rect, size: size)
        }
        // 枠と代わりの絵もオーバーレイと同じ向きに回す(描画と同じく時計回りが正)
        .rotationEffect(.degrees(placed.rotation))
        .position(x: rect.midX, y: rect.midY)
        .task(id: overlay.url) {
            proxyImage = nil
            let image = await PreviewProxyThumbnails.shared.image(for: overlay)
            if Task.isCancelled { return }
            proxyImage = image
        }
    }

    // MARK: - 枠の中の映す範囲(ダブルタップ → ドラッグで位置・ピンチで大きさ)

    private func enterContentMode(_ binding: Binding<OverlayClip>) {
        let overlay = binding.wrappedValue
        guard !(overlay.isImage && overlay.parallax.enabled) else { return }
        // ダブルタップしただけでは何も変えない(前は入っただけでゆっくりズームが切れ、「全体が見える」が「枠いっぱい」に
        // 変わったまま戻らなかった)。実際に動かし始めたときに切り替える(beginContent。下の案内で先に知らせる)
        UISelectionFeedbackGenerator().selectionChanged()
        contentStart = nil
        contentModeID = overlay.id
    }

    /// 「埋める」で枠に置いたときの元の絵の大きさ(プレビューの座標)
    private static func contentDisplaySize(_ overlay: OverlayClip, frame: CGSize, zoom: Double) -> CGSize {
        let src = overlay.displaySize
        guard src.width > 0, src.height > 0 else { return frame }
        let s = max(frame.width / src.width, frame.height / src.height) * CGFloat(min(max(zoom, 1), 4))
        return CGSize(width: src.width * s, height: src.height * s)
    }

    /// 枠に隙間ができない範囲に中心を収める(描画の OverlayRenderer と同じ)
    private static func clampedContentCenter(_ c: NormalizedPoint, overlay: OverlayClip, frame: CGSize, zoom: Double) -> NormalizedPoint {
        let disp = contentDisplaySize(overlay, frame: frame, zoom: zoom)
        let hw = min(Double(frame.width / max(disp.width, 1)) / 2, 0.5)
        let hh = min(Double(frame.height / max(disp.height, 1)) / 2, 0.5)
        return NormalizedPoint(x: min(max(c.x, hw), 1 - hw), y: min(max(c.y, hh), 1 - hh))
    }

    /// いま見せる映す範囲(動かしている途中ならその値)
    private func contentValue(_ overlay: OverlayClip, frame: CGSize) -> (center: NormalizedPoint, zoom: Double) {
        guard let start = contentStart else {
            let zoom = min(max(overlay.contentZoom, 1), 4)
            return (Self.clampedContentCenter(overlay.contentCenter, overlay: overlay, frame: frame, zoom: zoom), zoom)
        }
        let zoom = min(max(start.zoom * Double(contentMag), 1), 4)
        let disp = Self.contentDisplaySize(overlay, frame: frame, zoom: zoom)
        // 左右反転しているときは、絵が左右逆に映っているので、横のドラッグも逆向きに数える(指の向きに絵が付いてくるように)
        let dragX: CGFloat = overlay.flipHorizontal ? -contentDrag.width : contentDrag.width
        let moved = NormalizedPoint(x: start.center.x - Double(dragX / max(disp.width, 1)),
                                    y: start.center.y - Double(contentDrag.height / max(disp.height, 1)))
        return (Self.clampedContentCenter(moved, overlay: overlay, frame: frame, zoom: zoom), zoom)
    }

    private func overlayContentFrame(_ binding: Binding<OverlayClip>, size: CGSize) -> some View {
        let overlay = binding.wrappedValue
        let placed = Self.placedOverlayRect(overlay, at: frameTime(for: overlay.keyframes), in: size)
        let rect = placed.rect
        let frame = CGSize(width: max(rect.width, 28), height: max(rect.height, 28))
        let value = contentValue(overlay, frame: frame)
        let disp = Self.contentDisplaySize(overlay, frame: frame, zoom: value.zoom)
        return ZStack {
            // 動かしている間は、元の絵の代わりの絵で映す範囲を見せる(合成は離してから作り直す)
            if contentStart != nil, let image = proxyImage {
                Image(uiImage: image)
                    .resizable()
                    .frame(width: disp.width, height: disp.height)
                    .offset(x: CGFloat(0.5 - value.center.x) * disp.width,
                            y: CGFloat(0.5 - value.center.y) * disp.height)
                    .frame(width: frame.width, height: frame.height)
                    .clipped()
                    // 左右反転は、映す範囲を決めたあとの枠ごと入れ替える(描画の OverlayRenderer と同じ順番)
                    .scaleEffect(x: overlay.flipHorizontal ? -1 : 1, y: 1)
                    .allowsHitTesting(false)
            }
            RoundedRectangle(cornerRadius: 4)
                .stroke(VM.Palette.accent, lineWidth: 2)
                .shadow(color: Color.black.opacity(0.5), radius: 1)
        }
        .background(Color.white.opacity(0.001))
        .overlay(alignment: .topLeading) {
            Image(systemName: "crop")
                .font(.system(size: Self.badgeIconSize, weight: .bold))
                .foregroundStyle(.black)
                .padding(5)
                .background(VM.Palette.accent, in: Circle())
                .offset(x: -12, y: -12)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .bottom) {
            Text(overlay.reframe.isActive
                 ? String(localized: "顔を追いかけ中。2本指で大きさ・ドラッグで追いかけをやめて位置を決める")
                 : (overlay.fit != .fill || overlay.kenBurns.enabled)
                    ? String(localized: "動かすと「枠いっぱい」になり、ゆっくりズームは切れます。ダブルタップで終わる")
                    : String(localized: "ドラッグで映す位置・2本指で大きさ。ダブルタップで終わる"))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.black.opacity(0.7), in: Capsule())
                .padding(6)
                .allowsHitTesting(false)
        }
        .frame(width: frame.width, height: frame.height)
        .contentShape(Rectangle())
        .gesture(contentGesture(binding, frame: frame))
        .simultaneousGesture(TapGesture(count: 2).onEnded {
            UISelectionFeedbackGenerator().selectionChanged()
            contentModeID = nil
            contentStart = nil
        })
        .rotationEffect(.degrees(placed.rotation))
        .position(x: rect.midX, y: rect.midY)
        .onChange(of: overlay.fit) { _, fit in
            // 「収める」に戻したら、映す範囲は動かせないので終わる
            if fit != .fill {
                contentModeID = nil
                contentStart = nil
            }
        }
        .task(id: overlay.url) {
            proxyImage = nil
            let image = await PreviewProxyThumbnails.shared.image(for: overlay)
            if Task.isCancelled { return }
            proxyImage = image
        }
    }

    private func contentGesture(_ binding: Binding<OverlayClip>, frame: CGSize) -> some Gesture {
        let drag = DragGesture(minimumDistance: 2)
            .onChanged { value in
                beginContent(binding, frame: frame, isDrag: true)
                contentDragging = true
                contentDrag = value.translation
            }
            .onEnded { value in
                contentDrag = value.translation
                contentDragging = false
                finishContent(binding, frame: frame)
            }
        let pinch = MagnifyGesture()
            .onChanged { value in
                beginContent(binding, frame: frame, isDrag: false)
                contentPinching = true
                contentMag = value.magnification
            }
            .onEnded { value in
                contentMag = value.magnification
                contentPinching = false
                finishContent(binding, frame: frame)
            }
        return drag.simultaneously(with: pinch)
    }

    /// 顔を追いかけているときの、再生位置で枠の真ん中に来る点
    private func trackedCenter(_ overlay: OverlayClip) -> NormalizedPoint {
        let time = player?.currentTime ?? overlay.start
        return overlay.reframe.center(at: overlay.sourceStart + max(0, time - overlay.start) * overlay.speed)
    }

    private func beginContent(_ binding: Binding<OverlayClip>, frame: CGSize, isDrag: Bool) {
        var overlay = binding.wrappedValue
        // 顔を追いかけているときにドラッグしたら、追いかけをやめて、いまの位置から動かす
        // (ピンチの途中でも、ピンチの倍率はそのまま続ける)
        if isDrag, overlay.reframe.isActive {
            if contentStart == nil { history.record(project) }
            overlay.fit = .fill
            overlay.kenBurns.enabled = false
            let tracked = trackedCenter(overlay)
            let zoom = contentStart?.zoom ?? overlay.contentZoom
            overlay.contentCenter = tracked
            overlay.reframe.enabled = false
            binding.wrappedValue = overlay
            contentStart = (Self.clampedContentCenter(tracked, overlay: overlay, frame: frame, zoom: zoom), zoom)
            contentDrag = .zero
            return
        }
        guard contentStart == nil else { return }
        history.record(project)
        // 映す範囲を動かせるのは「枠いっぱい」でゆっくりズームが無いときだけ。動かし始めたここで切り替える
        if overlay.fit != .fill || overlay.kenBurns.enabled {
            overlay.fit = .fill
            overlay.kenBurns.enabled = false
            binding.wrappedValue = overlay
        }
        var start = contentValue(overlay, frame: frame)
        if overlay.reframe.isActive {
            start.center = Self.clampedContentCenter(trackedCenter(overlay), overlay: overlay, frame: frame, zoom: start.zoom)
        }
        contentStart = start
        contentDrag = .zero
        contentMag = 1
    }

    /// ドラッグもピンチも離したら書き込む(追いかけ中は大きさだけ)
    private func finishContent(_ binding: Binding<OverlayClip>, frame: CGSize) {
        guard !contentDragging, !contentPinching, contentStart != nil else { return }
        var overlay = binding.wrappedValue
        let value = contentValue(overlay, frame: frame)
        if !overlay.reframe.isActive {
            overlay.contentCenter = value.center
        }
        overlay.contentZoom = value.zoom
        binding.wrappedValue = overlay
        contentDrag = .zero
        contentMag = 1
        contentStart = nil
    }

    // MARK: - テキスト・ステッカーのつまみ(右上の「×」で消す、右下で大きさ)

    /// 大きさのつまみをドラッグし始めたときの状態(center・scale・rotation は再生位置の配置)
    private struct TextScaleStart {
        var scale: Double
        var rotation: Double
        /// 中心から右下の角へ向かう矢印(画面の向き。pt)。指の動きを足した長さの比で大きさを決める
        var corner: CGSize
        /// キーフレームがあれば、書く時刻と開始時の列
        var keyed: PreviewKeyedStart?
    }

    /// 枠に重ねる(枠と一緒に回転する)。小さな枠でも枠そのもの(ドラッグ・タップ)を隠さないよう、角の少し外側に置く
    private func textHandles(_ binding: Binding<TextClip>, size: CGSize, frame: CGSize) -> some View {
        let clipID: UUID = binding.wrappedValue.id
        let outset: CGFloat = 14
        return ZStack {
            if let onDeleteSelected, onSelect != nil {
                Button {
                    EditorHaptics.tap()
                    onDeleteSelected(.text(clipID))
                } label: {
                    handleKnob(systemImage: "xmark")
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "削除"))
                .offset(x: frame.width / 2 + outset, y: -frame.height / 2 - outset)
            }
            handleKnob(systemImage: "arrow.up.left.and.arrow.down.right")
                .accessibilityLabel(String(localized: "大きさを変える"))
                .offset(x: frame.width / 2 + outset, y: frame.height / 2 + outset)
                .gesture(textScaleGesture(binding, size: size, frame: frame)
                    .updating($handleLive) { _, state, _ in state = true })
        }
    }

    /// オーバーレイの枠の右上に置く「×」(テキストの枠と同じ見た目)。
    /// 画面いっぱいのオーバーレイでも押せるよう、プレビューの外へ出る分は内側へ寄せる
    @ViewBuilder
    private func overlayDeleteHandle(_ overlayID: UUID, rect: CGRect, size: CGSize) -> some View {
        if let onDeleteSelected, onSelect != nil {
            let knobX: CGFloat = max(min(rect.maxX + 14, size.width - 22), 22)
            let knobY: CGFloat = min(max(rect.minY - 14, 22), size.height - 22)
            Button {
                EditorHaptics.tap()
                onDeleteSelected(.overlay(overlayID))
            } label: {
                handleKnob(systemImage: "xmark")
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "削除"))
            .offset(x: knobX - rect.midX, y: knobY - rect.midY)
        }
    }

    /// 枠の角に置く白い丸のつまみ(見た目は 26pt、押せる範囲は 40pt)
    private func handleKnob(systemImage: String) -> some View {
        ZStack {
            Circle().fill(Color.white)
                .frame(width: 26, height: 26)
                .shadow(color: Color.black.opacity(0.5), radius: 2)
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.black)
        }
        .frame(width: 40, height: 40)
        .contentShape(Rectangle())
    }

    /// 右下のつまみのドラッグで大きさ(scale)を変える。中心は動かさない(2 本指のピンチと同じ結果)
    private func textScaleGesture(_ binding: Binding<TextClip>, size: CGSize, frame: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { value in
                var clip = binding.wrappedValue
                if textScaleStart == nil {
                    // 枠のドラッグやプレビュー全体のピンチが進んでいる間は始めない(同じ値を 2 か所から書かない)
                    guard !session.isActive else { return }
                    history.record(project)
                    openInteraction()
                    let keyed = keyedStart(for: clip)
                    pauseIfKeyed(keyed)
                    let placed = keyed?.value ?? Self.baseValue(clip)
                    let r = CGFloat(placed.rotation * Double.pi / 180)
                    let hx: CGFloat = frame.width / 2
                    let hy: CGFloat = frame.height / 2
                    textScaleStart = TextScaleStart(scale: placed.scale,
                                                    rotation: placed.rotation,
                                                    corner: CGSize(width: hx * cos(r) - hy * sin(r),
                                                                   height: hx * sin(r) + hy * cos(r)),
                                                    keyed: keyed)
                }
                guard let start = textScaleStart else { return }
                let before: CGFloat = hypot(start.corner.width, start.corner.height)
                guard before > 1 else { return }
                let after: CGFloat = hypot(start.corner.width + value.translation.width,
                                           start.corner.height + value.translation.height)
                let scale: Double = min(max(start.scale * Double(after / before), 0.2), 6)
                // 位置は書き換えない(端に置いたテキストは、端への固定を残したまま大きさだけ変わる)
                let center: NormalizedPoint = start.keyed?.value.center ?? clip.center
                writePlacement(center: center, scale: scale, rotation: start.rotation,
                               keyed: start.keyed, to: &clip, size: size)
                binding.wrappedValue = clip
            }
            .onEnded { _ in
                // 始めなかった(ピンチ中だった)つまみは、ピンチが開いた作り直しの停止を閉じない
                guard textScaleStart != nil else { return }
                textScaleStart = nil
                closeInteraction()
            }
    }

    // MARK: - 字幕(プレビューで選ぶ・動かす・タップで文字を直す)

    /// いまの時刻にこの字幕が映る範囲(ビュー座標)。映らない・大きさが分からないときは nil。
    /// 合成と同じ SubtitleRenderer.positioned で求める(黒帯のずらし・字幕ごとの置き場所を反映)
    private func captionRect(_ cue: SubtitleCue, size: CGSize, time: Double,
                             style override: SubtitleStyle? = nil) -> CGRect? {
        guard let canvas = player?.renderSize, canvas.width > 0, canvas.height > 0,
              size.width > 0, size.height > 0 else { return nil }
        let style: SubtitleStyle = override ?? cue.resolvedStyle(project.subtitleStyle)
        let lines: [String] = cue.displayLines(mode: style.displayMode)
        guard !lines.isEmpty else { return nil }
        let bar: CGFloat = DocumentaryRenderer.letterboxBarHeight(canvasSize: canvas, style: project.documentary)
        guard let image = SubtitleRenderer.positioned(lines: lines,
                                                      words: cue.words,
                                                      originalText: cue.text,
                                                      time: time,
                                                      cueStart: cue.start,
                                                      cueEnd: cue.end,
                                                      style: style,
                                                      renderSize: canvas,
                                                      letterboxBar: bar,
                                                      placement: cue.placement) else { return nil }
        let extent: CGRect = image.extent
        guard !extent.isInfinite, !extent.isEmpty else { return nil }
        let sx: CGFloat = size.width / canvas.width
        let sy: CGFloat = size.height / canvas.height
        // CoreImage は左下が原点なので、上下を返す
        return CGRect(x: extent.minX * sx, y: (canvas.height - extent.maxY) * sy,
                      width: extent.width * sx, height: extent.height * sy)
    }

    /// 選択中の字幕の枠。ドラッグでこの字幕だけ好きな位置へ(SubtitleCue.placement)、タップで文字を直す。
    /// 再生位置がこの字幕の外にあるとき(映っていないとき)は出さない
    @ViewBuilder
    private func captionFrame(_ binding: Binding<SubtitleCue>, size: CGSize) -> some View {
        let cue: SubtitleCue = binding.wrappedValue
        let time: Double = player?.currentTime ?? cue.start
        if time >= cue.start, time < cue.end,
           let rect = captionRect(cue, size: size, time: time) ?? captionRect(cue, size: size, time: cue.end - 0.01) {
            dashedFrame(width: rect.width, height: rect.height, badge: "arrow.up.and.down.and.arrow.left.and.right") {
                captionProxy(cue, height: rect.height)
            }
            // 枠で受けるのはドラッグ(位置。ふつうは字幕全部が一緒に動く)とタップ(文字を直す)
            .gesture(captionDragGesture(binding, size: size, rect: rect).updating($gestureLive) { _, state, _ in
                state = true
            })
            .gesture(TapGesture().onEnded { onEditSelected?(.subtitle(cue.id)) },
                     including: onSelect != nil ? .gesture : .none)
            // 右下のつまみで字幕全部の大きさ(2 本指のピンチと同じ。字幕デザインの文字サイズが変わる)
            .overlay {
                handleKnob(systemImage: "arrow.up.left.and.arrow.down.right")
                    .accessibilityLabel(String(localized: "大きさを変える"))
                    .offset(x: max(rect.width, 28) / 2 + 14, y: max(rect.height, 28) / 2 + 14)
                    .gesture(captionKnobGesture(rect: rect).updating($gestureLive) { _, state, _ in
                        state = true
                    })
            }
            .position(x: rect.midX, y: rect.midY)
        }
    }

    /// 字幕の代わりの絵(ドラッグ中だけ枠の中に出す。実際の描画は指を離したあとに合成が作り直す)
    private func captionProxy(_ cue: SubtitleCue, height: CGFloat) -> some View {
        let lines: [String] = cue.displayLines(mode: cue.resolvedStyle(project.subtitleStyle).displayMode)
        let fontSize: CGFloat = max(10, height / CGFloat(max(lines.count, 1)) * 0.5)
        return Text(lines.joined(separator: "\n"))
            .font(.system(size: fontSize, weight: .bold))
            .foregroundStyle(Color.white)
            .multilineTextAlignment(.center)
            .minimumScaleFactor(0.3)
            .padding(2)
            .shadow(color: Color.black.opacity(0.6), radius: 2)
            .opacity(0.7)
    }

    /// 字幕全部をずらすドラッグを始めたときの値
    private struct CaptionShiftStart {
        var offsetX: Double
        var offsetY: Double
        /// 始めたときの字幕の枠(ビュー座標)。映像の外へ出ない範囲を決める
        var rect: CGRect
    }

    /// 字幕の大きさのつまみをドラッグし始めたときの値
    private struct CaptionKnobStart {
        var sizeRatio: CGFloat
        /// 中心から右下の角へ向かう矢印(pt)。指の動きを足した長さの比で大きさを決める
        var corner: CGSize
    }

    /// 字幕の枠のドラッグ。ふつうは字幕全部を一緒にずらす(SubtitleStyle.offsetX / offsetY)。
    /// 1.12.116〜117 でこの字幕だけ置き場所を決めた字幕は、この字幕だけ動かす(SubtitleCue.placement。「位置を戻す」で外れる)
    private func captionDragGesture(_ binding: Binding<SubtitleCue>, size: CGSize, rect: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .onChanged { value in
                if captionDragStart == nil && captionShiftStart == nil {
                    // 大きさを変えている間は始めない(同じ字幕を 2 か所から書かない)
                    guard captionKnobStart == nil, captionPinchStart == nil else { return }
                    history.record(project)
                    openInteraction()
                    session.lastWrite = 0
                    let current = binding.wrappedValue
                    if current.placement != nil || current.individualStyle != nil ||
                    individualCaptionID == current.id {
                        captionDragStart = NormalizedPoint(x: Double(rect.midX / max(size.width, 1)),
                                                           y: Double(rect.midY / max(size.height, 1)))
                    } else {
                        // 始めの値は、いま実際に映っている場所から求める。保存してある値は、映像の外へ出ない範囲より
                        // 大きいことがある(スライダーで大きく下げたときなど)。そのまま使うと、戻す向きにドラッグしても
                        // その差の分だけ字幕が動かなかった
                        var offsetX: Double = project.subtitleStyle.offsetX
                        var offsetY: Double = project.subtitleStyle.offsetY
                        var unshifted: SubtitleStyle = project.subtitleStyle
                        unshifted.offsetX = 0
                        unshifted.offsetY = 0
                        let cue: SubtitleCue = binding.wrappedValue
                        let playhead: Double = player?.currentTime ?? cue.start
                        let time: Double = min(max(playhead, cue.start), max(cue.start, cue.end - 0.01))
                        if size.width > 0, size.height > 0,
                           let base = captionRect(cue, size: size, time: time, style: unshifted) {
                            offsetX = Double((rect.midX - base.midX) / size.width)
                            offsetY = Double((rect.midY - base.midY) / size.height)
                        }
                        captionShiftStart = CaptionShiftStart(offsetX: offsetX, offsetY: offsetY, rect: rect)
                    }
                }
                // 1 秒間に 30 回まで(テキストのドラッグと同じ)
                let now = CFAbsoluteTimeGetCurrent()
                if now - session.lastWrite < Self.minWriteInterval { return }
                session.lastWrite = now
                if let start = captionDragStart {
                    writeCaptionPlacement(binding, start: start, translation: value.translation, size: size, rect: rect)
                } else if let start = captionShiftStart {
                    writeCaptionShift(start, translation: value.translation, size: size)
                }
            }
            .onEnded { value in
                if let start = captionDragStart {
                    writeCaptionPlacement(binding, start: start, translation: value.translation, size: size, rect: rect)
                } else if let start = captionShiftStart {
                    writeCaptionShift(start, translation: value.translation, size: size)
                } else {
                    return
                }
                captionDragStart = nil
                captionShiftStart = nil
                closeInteraction()
            }
    }

    /// 字幕全部のずれを書く。動かしている字幕のかたまりが映像の外へ出ない範囲で、左右の真ん中の近くでは真ん中に吸い付く
    private func writeCaptionShift(_ start: CaptionShiftStart, translation: CGSize, size: CGSize) {
        let width: CGFloat = max(size.width, 1)
        let height: CGFloat = max(size.height, 1)
        let lowX: CGFloat = -start.rect.minX
        let highX: CGFloat = max(lowX, width - start.rect.maxX)
        let lowY: CGFloat = -start.rect.minY
        let highY: CGFloat = max(lowY, height - start.rect.maxY)
        var dx: CGFloat = min(max(translation.width, lowX), highX)
        let dy: CGFloat = min(max(translation.height, lowY), highY)
        let centerX: CGFloat = start.rect.midX + dx
        if abs(centerX - width / 2) < Self.centerSnapDistance {
            dx += width / 2 - centerX
        }
        let x: Double = start.offsetX + Double(dx / width)
        let y: Double = start.offsetY + Double(dy / height)
        if abs(project.subtitleStyle.offsetX - x) > 0.0001 || abs(project.subtitleStyle.offsetY - y) > 0.0001 {
            project.subtitleStyle.offsetX = x
            project.subtitleStyle.offsetY = y
        }
    }

    /// 2 本指のピンチで字幕全部の大きさを変える
    private func captionPinchGesture() -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                if captionPinchStart == nil {
                    // つまみ・ドラッグの途中で始まった 2 本指は無視する
                    guard captionKnobStart == nil, captionDragStart == nil, captionShiftStart == nil else { return }
                    history.record(project)
                    openInteraction()
                    session.lastWrite = 0
                    captionPinchStart = beginCaptionResize()
                }
                guard let start = captionPinchStart else { return }
                let now = CFAbsoluteTimeGetCurrent()
                if now - session.lastWrite < Self.minWriteInterval { return }
                session.lastWrite = now
                writeCaptionSize(start * value.magnification)
            }
            .onEnded { value in
                guard let start = captionPinchStart else { return }
                writeCaptionSize(start * value.magnification)
                captionPinchStart = nil
                closeInteraction()
            }
    }

    /// 右下のつまみのドラッグで字幕全部の大きさを変える(枠の中心からの距離の比)
    private func captionKnobGesture(rect: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { value in
                if captionKnobStart == nil {
                    guard captionPinchStart == nil, captionDragStart == nil, captionShiftStart == nil else { return }
                    history.record(project)
                    openInteraction()
                    session.lastWrite = 0
                    captionKnobStart = CaptionKnobStart(sizeRatio: beginCaptionResize(),
                                                        corner: CGSize(width: max(rect.width, 28) / 2,
                                                                       height: max(rect.height, 28) / 2))
                }
                guard let start = captionKnobStart else { return }
                let now = CFAbsoluteTimeGetCurrent()
                if now - session.lastWrite < Self.minWriteInterval { return }
                session.lastWrite = now
                writeCaptionSize(knobSize(start, translation: value.translation))
            }
            .onEnded { value in
                guard let start = captionKnobStart else { return }
                writeCaptionSize(knobSize(start, translation: value.translation))
                captionKnobStart = nil
                closeInteraction()
            }
    }

    private func knobSize(_ start: CaptionKnobStart, translation: CGSize) -> CGFloat {
        let before: CGFloat = hypot(start.corner.width, start.corner.height)
        guard before > 1 else { return start.sizeRatio }
        let after: CGFloat = hypot(start.corner.width + translation.width, start.corner.height + translation.height)
        return start.sizeRatio * after / before
    }

    /// 字幕デザインの文字サイズを書く(スライダーと同じ範囲に収める)
    private func beginCaptionResize() -> CGFloat {
        captionResizeID = nil
        guard let selected = selection?.subtitleID else {
            return project.subtitleStyle.sizeRatio
        }
        let id = captionFrameID(selected: selected)
        guard let cue = project.subtitles.first(where: { $0.id == id }) else {
            return project.subtitleStyle.sizeRatio
        }
        if cue.individualStyle != nil || individualCaptionID == id {
            captionResizeID = id
        }
        return cue.resolvedStyle(project.subtitleStyle).sizeRatio
    }

    private func writeCaptionSize(_ ratio: CGFloat) {
        guard ratio.isFinite else { return }
        let clamped: CGFloat = min(max(ratio, SubtitleStyle.sizeRange.lowerBound),
            SubtitleStyle.sizeRange.upperBound)

        if let id = captionResizeID {
            guard let i = project.subtitles.firstIndex(where: { $0.id == id }) else { return }
            var cue = project.subtitles[i]
            var style = cue.resolvedStyle(project.subtitleStyle)
            guard abs(style.sizeRatio - clamped) > 0.0002 else { return }
            style.sizeRatio = clamped
            cue.applyIndividualStyle(style, global: project.subtitleStyle)
            project.subtitles[i] = cue
            return
        }

        if abs(project.subtitleStyle.sizeRatio - clamped) > 0.0002 {
            project.subtitleStyle.sizeRatio = clamped
        }
    }

    private func writeCaptionPlacement(_ binding: Binding<SubtitleCue>, start: NormalizedPoint,
                                       translation: CGSize, size: CGSize, rect: CGRect) {
        let width: CGFloat = max(size.width, 1)
        let height: CGFloat = max(size.height, 1)
        var x: Double = start.x + Double(translation.width / width)
        let y: Double = start.y + Double(translation.height / height)
        // 左右の真ん中の近くでは真ん中に吸い付く(字幕は中央ぞろえが基本)
        if abs(x - 0.5) * Double(width) < Double(Self.centerSnapDistance) { x = 0.5 }
        // かたまりが映像の外へ出ないよう、中心を内側に収める
        let halfW: Double = min(Double(rect.width / width) / 2, 0.5)
        let halfH: Double = min(Double(rect.height / height) / 2, 0.5)
        let placed = NormalizedPoint(x: min(max(x, halfW), 1 - halfW), y: min(max(y, halfH), 1 - halfH))
        if binding.wrappedValue.placement != placed {
            binding.wrappedValue.placement = placed
        }
    }

    // MARK: - モザイクのハンドル(四隅で大きさ、上のつまみで回転)

    private enum MosaicCorner: CaseIterable {
        case topLeft, topRight, bottomLeft, bottomRight
        var sx: CGFloat { self == .topLeft || self == .bottomLeft ? -1 : 1 }
        var sy: CGFloat { self == .topLeft || self == .topRight ? -1 : 1 }
    }

    /// 四隅の●・回転のつまみをドラッグし始めたときの状態(center・scale・rotation は再生位置の配置)
    private struct MosaicHandleStart {
        var center: NormalizedPoint
        var scale: Double
        var rotation: Double
        /// 幅・高さ(画面比、scale 込み)
        var width: Double
        var height: Double
        /// キーフレームがあれば、書く時刻と開始時の列
        var keyed: PreviewKeyedStart?
    }

    private func makeMosaicHandleStart(_ clip: TextClip) -> MosaicHandleStart {
        let keyed = keyedStart(for: clip)
        pauseIfKeyed(keyed)
        let placed = keyed?.value ?? Self.baseValue(clip)
        return MosaicHandleStart(center: placed.center,
                                 scale: placed.scale,
                                 rotation: placed.rotation,
                                 width: clip.widthRatio * placed.scale,
                                 height: (clip.mosaic?.heightRatio ?? 0.22) * placed.scale,
                                 keyed: keyed)
    }

    /// 枠の中に重ねる(枠と一緒に回転する)。四隅の●で幅・高さ、上のつまみで回転。placed は再生位置の配置
    private func mosaicHandles(_ binding: Binding<TextClip>, placed: TextClip, size: CGSize, frame: CGSize) -> some View {
        let knobDistance: CGFloat = 30
        return ZStack {
            // 回転のつまみ(上辺の中央から線で伸びる)
            VStack(spacing: 0) {
                ZStack {
                    Circle().fill(Color.white)
                        .frame(width: 28, height: 28)
                        .shadow(color: Color.black.opacity(0.5), radius: 2)
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.black)
                }
                Rectangle()
                    .fill(Color.white.opacity(0.9))
                    .frame(width: 1.5, height: knobDistance - 14)
            }
            .frame(width: 44, height: 44 + knobDistance, alignment: .top)
            .contentShape(Rectangle())
            .offset(y: -frame.height / 2 - knobDistance - 8)
            .gesture(mosaicKnobGesture(binding, size: size, frame: frame, knobDistance: knobDistance + 8)
                .updating($handleLive) { _, state, _ in state = true })

            if mosaicKnobStart != nil {
                Text(verbatim: "\(Int(placed.rotation.rounded()))°")
                    .font(.system(size: 13, weight: .bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.black.opacity(0.7), in: Capsule())
                    .rotationEffect(.degrees(-placed.rotation))
                    .offset(y: -frame.height / 2 - knobDistance - 48)
                    .allowsHitTesting(false)
            }

            // 四隅の●(ドラッグで幅・高さ。向かいの角は動かない)
            ForEach(MosaicCorner.allCases, id: \.self) { corner in
                Circle()
                    .fill(Color.white)
                    .frame(width: 18, height: 18)
                    .overlay(Circle().stroke(Color.black.opacity(0.6), lineWidth: 1))
                    .shadow(color: Color.black.opacity(0.5), radius: 2)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                    .offset(x: corner.sx * frame.width / 2, y: corner.sy * frame.height / 2)
                    .gesture(mosaicCornerGesture(binding, corner: corner, size: size)
                        .updating($handleLive) { _, state, _ in state = true })
            }

            // テキストの枠と同じ「×」(右上の●の押せる範囲と重ならないよう、角の外側に離して置く)
            if let onDeleteSelected, onSelect != nil {
                Button {
                    EditorHaptics.tap()
                    onDeleteSelected(.text(placed.id))
                } label: {
                    handleKnob(systemImage: "xmark")
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "削除"))
                .offset(x: frame.width / 2 + 42, y: -frame.height / 2 - 42)
            }
        }
    }

    private func mosaicCornerGesture(_ binding: Binding<TextClip>, corner: MosaicCorner, size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { value in
                var clip = binding.wrappedValue
                if mosaicHandleStart == nil {
                    // 枠のドラッグやプレビュー全体のピンチが進んでいる間は●を始めない(同じ値を 2 か所から書かない)
                    guard !session.isActive else { return }
                    history.record(project)
                    openInteraction()
                    mosaicHandleStart = makeMosaicHandleStart(clip)
                }
                guard let start = mosaicHandleStart else { return }
                // 指の動きを、モザイクの向きに合わせた軸(枠の縦横)へ直す
                let r = CGFloat(start.rotation * Double.pi / 180)
                let dx = value.translation.width
                let dy = value.translation.height
                let lx = dx * cos(r) + dy * sin(r)
                let ly = -dx * sin(r) + dy * cos(r)
                let w0 = CGFloat(start.width) * size.width
                let h0 = CGFloat(start.height) * size.height
                let minSide: CGFloat = 24
                let w = max(minSide, w0 + corner.sx * lx)
                let h = max(minSide, h0 + corner.sy * ly)
                // 向かいの角を動かさない: 中心を枠の軸で (Δw/2, Δh/2) ずらし、画面の向きに戻す
                let sx = corner.sx * (w - w0) / 2
                let sy = corner.sy * (h - h0) / 2
                let shiftX = sx * cos(r) - sy * sin(r)
                let shiftY = sx * sin(r) + sy * cos(r)
                let scale = max(start.scale, 0.01)
                clip.widthRatio = min(max(Double(w / max(size.width, 1)) / scale, 0.02), 3)
                clip.mosaic?.heightRatio = min(max(Double(h / max(size.height, 1)) / scale, 0.02), 3)
                let center = NormalizedPoint(x: start.center.x + Double(shiftX / max(size.width, 1)),
                                             y: start.center.y + Double(shiftY / max(size.height, 1)))
                // 位置を書く(キーフレームがあれば再生位置のキーへ)。回転した枠が映像からはみ出さないようにする
                writePlacement(center: center, scale: start.scale, rotation: start.rotation,
                               keyed: start.keyed, to: &clip, size: size)
                binding.wrappedValue = clip
            }
            .onEnded { _ in
                // 始めなかった(ピンチ中だった)●は、ピンチが開いた作り直しの停止を閉じない
                guard mosaicHandleStart != nil else { return }
                mosaicHandleStart = nil
                closeInteraction()
            }
    }

    private func mosaicKnobGesture(_ binding: Binding<TextClip>, size: CGSize, frame: CGSize,
                                   knobDistance: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { value in
                var clip = binding.wrappedValue
                if mosaicKnobStart == nil {
                    // 枠のドラッグやプレビュー全体のピンチが進んでいる間はつまみを始めない
                    guard !session.isActive else { return }
                    history.record(project)
                    openInteraction()
                    mosaicKnobStart = makeMosaicHandleStart(clip)
                }
                guard let start = mosaicKnobStart else { return }
                // つまみの最初の位置(中心からのベクトル、画面の向き)に指の動きを足して角度にする
                let r0 = CGFloat(start.rotation * Double.pi / 180)
                let length = frame.height / 2 + knobDistance
                let knob = CGPoint(x: length * sin(r0), y: -length * cos(r0))
                let v = CGPoint(x: knob.x + value.translation.width, y: knob.y + value.translation.height)
                var degrees = atan2(Double(v.y), Double(v.x)) * 180 / Double.pi + 90
                if degrees > 180 { degrees -= 360 }
                if degrees < -180 { degrees += 360 }
                // 0° / 90° / 180° の近くは吸い付く
                for snap in [-180.0, -90.0, 0.0, 90.0, 180.0] where abs(degrees - snap) < 4 {
                    degrees = snap == 180 ? -180 : snap
                }
                // 角度を書く(キーフレームがあれば再生位置のキーへ)。回すと外接する範囲が広がるので、
                // 映像からはみ出す分は縮めて内側へ寄せる
                writePlacement(center: start.center, scale: start.scale, rotation: degrees,
                               keyed: start.keyed, to: &clip, size: size)
                binding.wrappedValue = clip
            }
            .onEnded { _ in
                guard mosaicKnobStart != nil else { return }
                mosaicKnobStart = nil
                closeInteraction()
            }
    }

    // MARK: - キーフレームのある部品(枠は再生位置の配置、書き込みは始めた時刻のキーへ)

    /// 枠を出す時刻(再生位置)。キーフレームの無い部品は基本の値をそのまま使うので再生位置を読まない(再描画を減らす)
    private func frameTime(for keyframes: [Keyframe]) -> Double {
        guard !keyframes.isEmpty, let player else { return 0 }
        return player.currentTime
    }

    /// キーを書く時刻 = 再生位置の、部品の先頭からの相対秒(範囲内に丸める。EditorKeyframePanel と同じ)
    private func keyTime(start: Double, duration: Double) -> Double {
        let now: Double = player?.currentTime ?? start
        return min(max(now - start, 0), max(duration, 0))
    }

    /// 基本の値(キーフレームを見ない配置)
    private static func baseValue(_ clip: TextClip) -> KeyframeInterpolator.Value {
        KeyframeInterpolator.Value(center: clip.center, scale: clip.scale, rotation: clip.rotation, opacity: clip.opacity)
    }

    private static func baseValue(_ overlay: OverlayClip) -> KeyframeInterpolator.Value {
        KeyframeInterpolator.Value(center: NormalizedPoint(x: overlay.frame.midX, y: overlay.frame.midY),
                                   scale: 1, rotation: overlay.rotation, opacity: overlay.opacity)
    }

    /// キーフレームのある部品なら、ジェスチャーを始めた再生位置のキーの時刻と補間値(無ければ nil)
    private func keyedStart(for clip: TextClip) -> PreviewKeyedStart? {
        guard !clip.keyframes.isEmpty || keyframeMode else { return nil }
        let time = keyTime(start: clip.start, duration: clip.duration)
        // キーが無いとき(キーフレームのパネルで最初のキーを作る)は、いま見えている位置(端に置いた文字は求めた位置)から
        let value = KeyframeInterpolator.value(at: time, keyframes: clip.keyframes,
                                               fallback: Self.baseValue(resolvingEdge(clip)))
        return PreviewKeyedStart(time: time, value: value, keyframes: clip.keyframes)
    }

    private func keyedStart(for overlay: OverlayClip) -> PreviewKeyedStart? {
        guard !overlay.keyframes.isEmpty || keyframeMode else { return nil }
        let time = keyTime(start: overlay.start, duration: overlay.duration)
        let value = KeyframeInterpolator.value(at: time, keyframes: overlay.keyframes, fallback: Self.baseValue(overlay))
        return PreviewKeyedStart(time: time, value: value, keyframes: overlay.keyframes)
    }

    /// 別のジェスチャーが終わったあと、キーの時刻はそのままに補間値と列を今の状態に合わせ直す
    private func reseeded(_ keyed: PreviewKeyedStart?, keyframes: [Keyframe],
                          fallback: KeyframeInterpolator.Value) -> PreviewKeyedStart? {
        guard let keyed, !keyframes.isEmpty || keyframeMode else { return nil }
        let value = KeyframeInterpolator.value(at: keyed.time, keyframes: keyframes, fallback: fallback)
        return PreviewKeyedStart(time: keyed.time, value: value, keyframes: keyframes)
    }

    /// キーフレームを書き換えるときは再生を止める(枠と書き込み先の時刻がずれないように)
    private func pauseIfKeyed(_ keyed: PreviewKeyedStart?) {
        guard keyed != nil else { return }
        player?.pause()
    }

    /// 位置・大きさ(scale)・角度をテキスト/モザイクに書く。
    /// キーフレームがあれば(keyed)基本の値は変えず、ジェスチャーを始めた時刻のキーに書く(KeyframeEditing)
    private func writePlacement(center: NormalizedPoint, scale: Double, rotation: Double,
                                keyed: PreviewKeyedStart?, to clip: inout TextClip, size: CGSize) {
        if let keyed {
            let value = KeyframeInterpolator.Value(center: center, scale: scale, rotation: rotation,
                                                   opacity: keyed.value.opacity)
            clip.keyframes = KeyframeEditing.applying(value, from: keyed.value, at: keyed.time, to: keyed.keyframes,
                                                      perKey: keyframeMode)
        } else {
            clip.center = center
            clip.scale = scale
            clip.rotation = rotation
            // モザイクは、回転した枠が映像からはみ出さないようにする(テキストはそのまま)
            if clip.isMosaic { clip.keepMosaicInside(size) }
        }
    }

    // MARK: - 縦動画の隠れやすい範囲(TikTok・リールの右のボタン列と下の説明文)

    /// 縦長(9:16 前後)の映像か
    private static func isTallCanvas(_ size: CGSize) -> Bool {
        size.width > 0 && size.height >= size.width * 1.6
    }

    /// テキスト(モザイク以外)かオーバーレイの枠をドラッグしている間だけ出す
    private func showsSafeArea(size: CGSize) -> Bool {
        guard gestureLive, Self.isTallCanvas(size) else { return false }
        if let id = selection?.textID {
            return project.textClips.first(where: { $0.id == id })?.isMosaic == false
        }
        // 字幕も、SNS のボタンや説明文に隠れやすい範囲を見ながら動かせるようにする
        return selection?.overlayID != nil || selection?.subtitleID != nil
    }

    /// 隠れやすい範囲を薄く塗る(中心が入ると少し濃く、黄色寄りにする)
    private func safeAreaBands(size: CGSize) -> some View {
        let fill: Color = safeAreaWarning ? VM.Palette.warning.opacity(0.22) : Color.white.opacity(0.10)
        let top: CGFloat = CGFloat(VerticalSafeArea.topEdge) * size.height
        let bottom: CGFloat = CGFloat(VerticalSafeArea.bottomEdge) * size.height
        let right: CGFloat = CGFloat(VerticalSafeArea.rightEdge) * size.width
        return ZStack(alignment: .topLeading) {
            Rectangle().fill(fill)
                .frame(width: size.width, height: top)
            Rectangle().fill(fill)
                .frame(width: max(size.width - right, 0), height: max(bottom - top, 0))
                .offset(x: right, y: top)
            Rectangle().fill(fill)
                .frame(width: size.width, height: max(size.height - bottom, 0))
                .offset(y: bottom)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    /// 縦長の映像では、隠れやすい範囲の境目から 8 pt 以内に来た中心を境目に吸い付ける。
    /// 範囲に入った瞬間と吸い付いた瞬間に軽く振動する
    private func safeAreaAdjusted(_ center: NormalizedPoint, size: CGSize) -> NormalizedPoint {
        guard session.dragActive, Self.isTallCanvas(size) else { return center }
        var c = center
        var snapped = false
        if abs(CGFloat(c.y - VerticalSafeArea.bottomEdge)) * size.height <= Self.centerSnapDistance {
            c.y = VerticalSafeArea.bottomEdge
            snapped = true
        } else if abs(CGFloat(c.y - VerticalSafeArea.topEdge)) * size.height <= Self.centerSnapDistance {
            c.y = VerticalSafeArea.topEdge
            snapped = true
        }
        if abs(CGFloat(c.x - VerticalSafeArea.rightEdge)) * size.width <= Self.centerSnapDistance {
            c.x = VerticalSafeArea.rightEdge
            snapped = true
        }
        let unsafe = VerticalSafeArea.isUnsafe(c)
        if (snapped && !session.safeEdgeSnapped) || (unsafe && !safeAreaWarning) {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        session.safeEdgeSnapped = snapped
        if safeAreaWarning != unsafe {
            safeAreaWarning = unsafe
        }
        return c
    }

    // MARK: - 吸い付き(中央の位置・0 / 90 / 180 度)

    /// 中央に吸い付いている間の細い線(縦 = x、横 = y)
    @ViewBuilder
    private func snapGuides(size: CGSize) -> some View {
        if snapGuide.x {
            Rectangle()
                .fill(Color.yellow.opacity(0.9))
                .frame(width: 1, height: size.height)
                .position(x: size.width / 2, y: size.height / 2)
                .allowsHitTesting(false)
        }
        if snapGuide.y {
            Rectangle()
                .fill(Color.yellow.opacity(0.9))
                .frame(width: size.width, height: 1)
                .position(x: size.width / 2, y: size.height / 2)
                .allowsHitTesting(false)
        }
    }

    /// ドラッグの始まりで、すでに中央にある軸は「吸い付き済み」にしておく(始めた瞬間に振動させない)
    private func seedSnapGuides(size: CGSize) {
        let c = session.startCenter
        session.safeEdgeSnapped = false
        snapGuide = (abs(CGFloat(c.x - 0.5)) * size.width <= Self.centerSnapDistance,
                     abs(CGFloat(c.y - 0.5)) * size.height <= Self.centerSnapDistance)
    }

    private func clearSnapGuides() {
        if snapGuide.x || snapGuide.y {
            snapGuide = (false, false)
        }
        if safeAreaWarning {
            safeAreaWarning = false
        }
    }

    /// ドラッグ中、中心が映像の中央(0.5)から 8 pt 以内なら縦・横それぞれ別に吸い付ける。
    /// 吸い付いている軸は細い線で示し、吸い付いた瞬間に 1 回だけ振動する。
    /// guardsSafeArea のときは縦動画の隠れやすい範囲の境目にも吸い付く
    private func snappedCenter(_ center: NormalizedPoint, size: CGSize, guardsSafeArea: Bool = true) -> NormalizedPoint {
        guard session.dragActive else { return center }
        var c = center
        let snapX = abs(CGFloat(c.x - 0.5)) * size.width <= Self.centerSnapDistance
        let snapY = abs(CGFloat(c.y - 0.5)) * size.height <= Self.centerSnapDistance
        if snapX { c.x = 0.5 }
        if snapY { c.y = 0.5 }
        if (snapX && !snapGuide.x) || (snapY && !snapGuide.y) {
            UISelectionFeedbackGenerator().selectionChanged()
        }
        if snapGuide.x != snapX || snapGuide.y != snapY {
            snapGuide = (snapX, snapY)
        }
        return guardsSafeArea ? safeAreaAdjusted(c, size: size) : c
    }

    /// ちょうど 0 / ±90 / 180 にあるならその角度(吸い付き済みとして扱う)
    private static func snapTarget(near rotation: Double) -> Double? {
        let r = KeyframeEditing.normalizedDegrees(rotation)
        return [-180.0, -90.0, 0.0, 90.0, 180.0].first { abs(r - $0) < 0.001 }
    }

    /// 2 本指の回転の角度を決める。6° 未満は無視し(一度超えたら以後は指に付いてくる)、
    /// 0 / ±90 / 180 の 4° 以内は吸い付く(吸い付いた瞬間に 1 回だけ振動)
    private func rotationWithSnap(start: Double, delta: Double) -> Double {
        // キーフレームのパネルでは、角度を回した向きのまま持つ(−180…180 に折り返さない)。キーの間は角度をそのまま
        // 足し引きして動かすので、折り返すと、時計回りに半回転させたのに再生では反対向きに回っていた。範囲は ±180 まで
        if keyframeMode {
            let base = min(max(start, -180), 180)
            if !session.rotateUnlocked {
                if abs(delta) < Self.rotationDeadZone { return base }
                session.rotateUnlocked = true
            }
            var turned = min(max(base + delta, -180), 180)
            var snappedTurn: Double? = nil
            for target in [-180.0, -90.0, 0.0, 90.0, 180.0] where abs(turned - target) < Self.rotationSnap {
                turned = target
                snappedTurn = turned
            }
            if let snappedTurn, snappedTurn != session.snappedRotation {
                UISelectionFeedbackGenerator().selectionChanged()
            }
            session.snappedRotation = snappedTurn
            return turned
        }
        if !session.rotateUnlocked {
            if abs(delta) < Self.rotationDeadZone { return KeyframeEditing.normalizedDegrees(start) }
            session.rotateUnlocked = true
        }
        var rotation = KeyframeEditing.normalizedDegrees(start + delta)
        var snapped: Double? = nil
        for target in [-180.0, -90.0, 0.0, 90.0, 180.0] where abs(rotation - target) < Self.rotationSnap {
            rotation = target == 180 ? -180 : target
            snapped = rotation
        }
        if let snapped, snapped != session.snappedRotation {
            UISelectionFeedbackGenerator().selectionChanged()
        }
        session.snappedRotation = snapped
        return rotation
    }

    // MARK: - プレビュー全体のピンチ・回転(選択中のテキスト/オーバーレイ)

    /// 選択中の部品の大きさ・角度を、プレビューのどこで始めた 2 本指でも変えられるようにする
    private func previewPinchGesture(size: CGSize) -> some Gesture {
        let magnify = MagnifyGesture()
            .onChanged { value in
                // ●・つまみのドラッグ中に始まった 2 本指は無視する(そのドラッグが終わるまで)
                guard !mosaicHandleActive else { return }
                beginSelectedIfNeeded()
                session.magnifyActive = true
                session.rawMagnify = value.magnification
                applySelected(size: size, force: false)
            }
            .onEnded { _ in
                guard !mosaicHandleActive else { return }
                applySelected(size: size, force: true)
                endSelectedGesture {
                    session.rawMagnify = 1
                    session.baseMagnify = 1
                    session.magnifyActive = false
                }
            }

        let rotate = RotateGesture()
            .onChanged { value in
                guard !mosaicHandleActive else { return }
                beginSelectedIfNeeded()
                session.rotateActive = true
                session.rawRotate = value.rotation.degrees
                applySelected(size: size, force: false)
            }
            .onEnded { _ in
                guard !mosaicHandleActive else { return }
                applySelected(size: size, force: true)
                endSelectedGesture {
                    session.rawRotate = 0
                    session.baseRotate = 0
                    session.rotateActive = false
                    // 次にひねるときも 6° を超えてから付いてくる
                    session.rotateUnlocked = false
                }
            }

        return magnify.simultaneously(with: rotate)
    }

    private func beginSelectedIfNeeded() {
        if let id = selection?.textID, let binding = project.textClipBinding(id: id) {
            beginIfNeeded(text: binding.wrappedValue)
        } else if let id = selection?.overlayID, let binding = project.overlayBinding(id: id) {
            beginIfNeeded(overlay: binding.wrappedValue)
        }
    }

    private func applySelected(size: CGSize, force: Bool) {
        guard session.isActive else { return }
        if let id = selection?.textID, let binding = project.textClipBinding(id: id) {
            applyText(binding, size: size, force: force)
        } else if let id = selection?.overlayID, let binding = project.overlayBinding(id: id) {
            applyOverlay(binding, size: size, force: force)
        }
    }

    private func endSelectedGesture(cleanup: () -> Void) {
        if let id = selection?.textID, let binding = project.textClipBinding(id: id) {
            endGesture(text: binding.wrappedValue, cleanup: cleanup)
        } else if let id = selection?.overlayID, let binding = project.overlayBinding(id: id) {
            endGesture(overlay: binding.wrappedValue, cleanup: cleanup)
        } else {
            // 部品が消えた・選択が外れた: 状態だけ片付ける
            cleanup()
            finishInteractionIfNeeded()
        }
    }

    // MARK: - テキストのジェスチャー

    private func beginIfNeeded(text clip: TextClip) {
        guard !session.isActive else { return }
        history.record(project)
        let keyed = keyedStart(for: clip)
        pauseIfKeyed(keyed)
        seedStart(text: clip, keyed: keyed)
        session.resetDeltas()
        session.resetFlags()
        session.lastWrite = 0
        session.rotateUnlocked = false
        session.snappedRotation = Self.snapTarget(near: session.startRotation)
        session.isActive = true
        openInteraction()
    }

    /// 開始値を clip の配置に合わせる(キーフレームがあれば、書く時刻の補間値)
    private func seedStart(text clip: TextClip, keyed: PreviewKeyedStart?) {
        let placed = keyed?.value ?? Self.baseValue(resolvingEdge(clip))
        session.startCenter = placed.center
        session.startScale = placed.scale
        session.startRotation = placed.rotation
        session.startWidthRatio = clip.widthRatio
        session.startHeightRatio = clip.mosaic?.heightRatio ?? 0.22
        session.keyed = keyed
    }

    private func endGesture(text clip: TextClip, cleanup: () -> Void) {
        seedStart(text: clip, keyed: reseeded(session.keyed, keyframes: clip.keyframes,
                                              fallback: Self.baseValue(resolvingEdge(clip))))
        session.rebase()
        cleanup()
        if !session.anyActive {
            session.isActive = false
            clearSnapGuides()
            closeInteraction()
        }
    }

    private func applyText(_ binding: Binding<TextClip>, size: CGSize, force: Bool) {
        let now = CFAbsoluteTimeGetCurrent()
        if !force, now - session.lastWrite < Self.minWriteInterval { return }
        session.lastWrite = now

        var clip = binding.wrappedValue
        let rotation = rotationWithSnap(start: session.startRotation, delta: session.effectiveRotate)
        // 指で動かす・回すと端への固定は終わり。いま見えている位置から続ける
        // (キーフレームがある間は固定を使わず、開始値は seedStart が入れた再生位置の補間値のまま)
        if session.keyed == nil, clip.edgeAnchor != nil, session.dragActive || rotation != clip.rotation {
            let shown = resolvingEdge(clip).center
            clip.center = shown
            clip.edgeAnchor = nil
            session.startCenter = shown
        }
        let d = session.effectiveDrag
        let cx = session.startCenter.x + Double(d.width / max(size.width, 1))
        let cy = session.startCenter.y + Double(d.height / max(size.height, 1))
        // ドラッグしていないときは位置を書かない(ピンチで端に揃え直した位置を、開始時の値で戻さない)
        let center: NormalizedPoint
        if session.dragActive {
            center = snappedCenter(NormalizedPoint(x: min(max(cx, -0.25), 1.25), y: min(max(cy, -0.25), 1.25)),
                                   size: size, guardsSafeArea: !clip.isMosaic)
        } else {
            // モザイクは開始値から書く(内側へ寄せた値を次のティックの元にしない)
            center = session.keyed?.value.center ?? (clip.isMosaic ? session.startCenter : clip.center)
        }
        var scale = min(max(session.startScale * Double(session.effectiveMagnify), 0.2), 6)
        if session.keyed != nil, clip.isMosaic {
            // キーフレームのあるモザイクの大きさは幅・高さの比率で持ち、キーの scale は変えない
            // (顔モザイクのキーは scale 1 のまま。ContentView の顔モザイクと同じ持ち方)
            let m = Double(session.effectiveMagnify)
            clip.widthRatio = min(max(session.startWidthRatio * m, 0.02), 3)
            clip.mosaic?.heightRatio = min(max(session.startHeightRatio * m, 0.02), 3)
            scale = session.startScale
        }
        writePlacement(center: center, scale: scale, rotation: rotation, keyed: session.keyed, to: &clip, size: size)
        binding.wrappedValue = clip
    }

    /// 枠のドラッグ(位置)。ピンチ・回転は previewPinchGesture がプレビュー全体で受ける
    private func textDragGesture(_ binding: Binding<TextClip>, size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .onChanged { value in
                beginIfNeeded(text: binding.wrappedValue)
                if !session.dragActive {
                    session.dragActive = true
                    seedSnapGuides(size: size)
                }
                session.rawDrag = value.translation
                applyText(binding, size: size, force: false)
            }
            .onEnded { _ in
                applyText(binding, size: size, force: true)
                endGesture(text: binding.wrappedValue) {
                    session.rawDrag = .zero
                    session.baseDrag = .zero
                    session.dragActive = false
                    clearSnapGuides()
                }
            }
    }

    // MARK: - オーバーレイのジェスチャー

    private func beginIfNeeded(overlay: OverlayClip) {
        guard !session.isActive else { return }
        history.record(project)
        let keyed = keyedStart(for: overlay)
        pauseIfKeyed(keyed)
        seedStart(overlay: overlay, keyed: keyed)
        session.resetDeltas()
        session.resetFlags()
        session.lastWrite = 0
        session.rotateUnlocked = false
        session.snappedRotation = Self.snapTarget(near: session.startRotation)
        session.isActive = true
        openInteraction()
    }

    /// 開始値をオーバーレイの配置に合わせる(キーフレームがあれば、書く時刻の補間値)
    private func seedStart(overlay: OverlayClip, keyed: PreviewKeyedStart?) {
        let placed = keyed?.value ?? Self.baseValue(overlay)
        session.startFrame = overlay.frame
        session.startCenter = placed.center
        session.startScale = placed.scale
        session.startRotation = placed.rotation
        session.keyed = keyed
    }

    private func endGesture(overlay: OverlayClip, cleanup: () -> Void) {
        seedStart(overlay: overlay,
                  keyed: reseeded(session.keyed, keyframes: overlay.keyframes, fallback: Self.baseValue(overlay)))
        session.rebase()
        cleanup()
        if !session.anyActive {
            session.isActive = false
            clearSnapGuides()
            closeInteraction()
        }
    }

    private func applyOverlay(_ binding: Binding<OverlayClip>, size: CGSize, force: Bool) {
        let now = CFAbsoluteTimeGetCurrent()
        if !force, now - session.lastWrite < Self.minWriteInterval { return }
        session.lastWrite = now

        var overlay = binding.wrappedValue
        let d = session.effectiveDrag
        let cx = session.startCenter.x + Double(d.width / max(size.width, 1))
        let cy = session.startCenter.y + Double(d.height / max(size.height, 1))
        let rotation = rotationWithSnap(start: session.startRotation, delta: session.effectiveRotate)
        if let keyed = session.keyed {
            // キーフレームがあるとき: 枠(基本の値)は変えず、位置・大きさ・角度を始めた時刻のキーに書く
            // 2 本指だけ(大きさ・角度)のときは位置に触らない。範囲に丸めると、画面の外にあるキーでは
            // 丸めた分が「位置を動かした」と数えられ、動きの道すじごとずれてしまう
            let center = session.dragActive
                ? snappedCenter(NormalizedPoint(x: min(max(cx, min(-0.25, session.startCenter.x)), max(1.25, session.startCenter.x)),
                                                y: min(max(cy, min(-0.25, session.startCenter.y)), max(1.25, session.startCenter.y))),
                                size: size)
                : keyed.value.center
            let scale = min(max(session.startScale * Double(session.effectiveMagnify), 0.05), 6)
            let value = KeyframeInterpolator.Value(center: center, scale: scale, rotation: rotation,
                                                   opacity: keyed.value.opacity)
            overlay.keyframes = KeyframeEditing.applying(value, from: keyed.value, at: keyed.time, to: keyed.keyframes,
                                                         perKey: keyframeMode)
        } else {
            // 「全体が見える」は枠を素材の縦横比に合わせる(前に置いた余白のある枠も、触ったときにそろう。見た目は変わらない)
            var f = session.startFrame
            // マスク・角丸は枠に対する大きさなので、使っているときは枠を変えない(見た目が変わる)
            if overlay.fit == .fit, overlay.mask.shape == .none, overlay.cornerRadius <= 0,
               size.width > 0, size.height > 0 {
                f = overlay.aspectFitted(f, canvasAspect: Double(size.width / size.height))
            }
            // 画面より大きくもできる(一辺 3 倍まで。はみ出した分は映らない)
            let maxSide = NormalizedRect.maxOverlaySide
            var w = min(max(f.width * Double(session.effectiveMagnify), 0.05), maxSide)
            var h = f.width > 0 ? f.height * (w / f.width) : f.height
            if h > maxSide {
                w = w * maxSide / h
                h = maxSide
            }
            let center = snappedCenter(NormalizedPoint(x: cx, y: cy), size: size)
            overlay.frame = NormalizedRect(x: center.x - w / 2, y: center.y - h / 2, width: w, height: h).movable()
            overlay.rotation = rotation
        }
        binding.wrappedValue = overlay
    }

    /// 枠のドラッグ(位置)。ピンチ・回転は previewPinchGesture がプレビュー全体で受ける
    private func overlayDragGesture(_ binding: Binding<OverlayClip>, size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .onChanged { value in
                beginIfNeeded(overlay: binding.wrappedValue)
                if !session.dragActive {
                    session.dragActive = true
                    seedSnapGuides(size: size)
                }
                session.rawDrag = value.translation
                applyOverlay(binding, size: size, force: false)
            }
            .onEnded { _ in
                applyOverlay(binding, size: size, force: true)
                endGesture(overlay: binding.wrappedValue) {
                    session.rawDrag = .zero
                    session.baseDrag = .zero
                    session.dragActive = false
                    clearSnapGuides()
                }
            }
    }
}

// MARK: - ドラッグ中の代わりの絵(オーバーレイ素材のサムネイル)

/// オーバーレイ素材の小さなサムネイル。URL ごとに覚えておく(数が増えたら捨てる)
@MainActor
final class PreviewProxyThumbnails {
    static let shared = PreviewProxyThumbnails()

    private var cache: [URL: UIImage] = [:]
    nonisolated private static let maxPixelSize: CGFloat = 480

    func image(for overlay: OverlayClip) async -> UIImage? {
        let url = overlay.url
        if let cached = cache[url] { return cached }
        let image: UIImage?
        if overlay.isImage {
            image = await Task.detached(priority: .userInitiated) {
                PreviewProxyThumbnails.loadPhoto(url)
            }.value
        } else {
            image = await PreviewProxyThumbnails.loadVideoFrame(url, at: overlay.sourceStart)
        }
        if let image {
            if cache.count >= 24 {
                cache.removeAll()
            }
            cache[url] = image
        }
        return image
    }

    nonisolated static func loadPhoto(_ url: URL) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(maxPixelSize)
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cgImage)
    }

    nonisolated static func loadVideoFrame(_ url: URL, at seconds: Double) async -> UIImage? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixelSize, height: maxPixelSize)
        let time = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        do {
            let result = try await generator.image(at: time)
            return UIImage(cgImage: result.image)
        } catch {
            return nil
        }
    }
}
