import SwiftUI
import UIKit

// =====================================================================
// メインクリップのキーフレーム(クリップの「モーション」→「キーフレーム」のパネル)を、プレビューを指で動かして決める。
//   ドラッグ       → 位置(映像の中央から 8 pt 以内は吸い付く)
//   ピンチ         → 大きさ(0.2〜4 倍。1 倍の近くは吸い付く)
//   2 本指で回す   → 角度(6° 未満は無視。0 / ±90 / 180 の 4° 以内は吸い付く)
// 書く先は再生位置のキー(無ければ、いまの補間値からキーを作る)。パネルのスライダーと同じ決まり
// (同じ時刻 = KeyframeEditing.sameTimeTolerance 以内のキーは id・イージングを引き継いで置き換える)。
// プレビューの外側(上下・左右の黒帯)で始めても動かせる。
// 動かしている間は合成を作り直さず(player.beginInteraction)、player.setLiveClipKeyframes でいまのコマに入れる。
// パネルを開いている間は、動かせる映像の枠(作品の枠をいまのキーで動かした形)を点線で出す。
// 座標: このモディファイアはプレビューの置き場所いっぱいに広がり、映像(作品の縦横比でアスペクトフィット)はその中央
// =====================================================================

/// ジェスチャー中の状態(再描画を起こさないよう class で持つ)
final class ClipKeyframeGestureSession {
    var isActive = false
    var clipID: UUID?
    /// キーを書く元素材上の秒
    var keyTime: Double = 0
    /// 置き換えるキー(同じ時刻のキー。id・イージングを引き継ぐ)
    var existing: Keyframe?
    /// 再生位置にキーが無いときに作るキーの id(1 回の操作の間は同じ id を使う。書くたびに変えると、同じ値でも「変わった」と数えてしまう)
    var newKeyID = UUID()
    /// 始めたときのキーの列と、書く時刻の補間値
    var startKeyframes: [Keyframe] = []
    var startValue = ClipKeyframeTrack.identity
    /// いま書いている値(点線の枠もこれで出す)
    var currentValue = ClipKeyframeTrack.identity
    /// 指で動かした分(pt)。2 本指の間は足さない
    var drag = CGSize.zero
    var lastTranslation: CGSize?
    var magnify: CGFloat = 1
    var rotate: Double = 0
    /// 2 本指の回転が 6° を超えて「本当に回している」と分かったか
    var rotateUnlocked = false
    var snappedRotation: Double?
    var centerSnapped = false
    var scaleSnapped = false
    var lastWrite: CFAbsoluteTime = 0
    /// この操作で履歴を記録したか(値が初めて変わったときに記録する)
    var historyRecorded = false
}

extension View {
    /// メインクリップのキーフレームのパネルを開いている間、プレビューのドラッグ・ピンチ・回転で再生位置のキーを決められるようにする
    func clipKeyframeGestures(project: EditorProject, history: EditorHistory, player: PlayerController,
                              clipID: UUID?) -> some View {
        modifier(ClipKeyframeGestureModifier(project: project, history: history, player: player, clipID: clipID))
    }
}

struct ClipKeyframeGestureModifier: ViewModifier {
    let project: EditorProject
    let history: EditorHistory
    let player: PlayerController
    /// 動かすクリップ(nil なら何もしない)
    let clipID: UUID?

    @State private var session = ClipKeyframeGestureSession()
    /// 動かしている途中のいまの値(点線の枠に使う。nil なら再生位置の値)
    @State private var liveValue: KeyframeInterpolator.Value?
    @GestureState private var gestureLive = false

    /// 1 秒間に 30 回まで
    private static let minWriteInterval: CFAbsoluteTime = 1.0 / 30.0
    private static let rotationDeadZone = 6.0
    private static let rotationSnap = 4.0
    private static let centerSnapDistance: CGFloat = 8
    private static let scaleRange: ClosedRange<Double> = 0.2...4

    func body(content: Content) -> some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack {
                content
                if let clipID {
                    ClipKeyframeOutline(project: project, player: player, clipID: clipID,
                                        liveValue: liveValue, canvas: canvasRect(in: size))
                        // 点線の枠は、大きくした・端へ寄せたクリップではプレビューの外(シークバーなど)まで
                        // はみ出していたので、プレビューの置き場所で切る
                        .frame(width: size.width, height: size.height)
                        .clipped()
                        .allowsHitTesting(false)
                }
            }
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
            .simultaneousGesture(keyframeGesture(size: size).updating($gestureLive) { _, state, _ in
                state = true
            }, including: clipID != nil ? .all : .subviews)
        }
        .onChange(of: gestureLive) { _, live in
            // キャンセルで onEnded が来ないときも、合成の作り直しの停止を必ず解く
            if !live { finish() }
        }
        .onChange(of: clipID) { _, _ in finish() }
        .onDisappear { finish() }
    }

    // MARK: - 座標

    private var canvasAspect: Double {
        let size = player.renderSize
        guard size.width > 0, size.height > 0 else { return 9.0 / 16.0 }
        return Double(size.width / size.height)
    }

    private func canvasRect(in size: CGSize) -> CGRect {
        ClipFramingMath.canvasRect(in: size, canvasAspect: canvasAspect)
    }

    // MARK: - ジェスチャー

    private func keyframeGesture(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 6)
            .simultaneously(with: MagnifyGesture())
            .simultaneously(with: RotateGesture())
            .onChanged { value in
                guard let clipID else { return }
                if !session.isActive {
                    guard begin(clipID) else { return }
                }
                let magnification = value.first?.second?.magnification
                let rotation = value.second?.rotation.degrees
                let twoFingers = magnification != nil || rotation != nil
                // 数として使えない値(無限大など)は捨てる(キーに入ると、そのプロジェクトが保存できなくなる)
                if let magnification, magnification.isFinite, magnification > 0 { session.magnify = magnification }
                if let rotation, rotation.isFinite { session.rotate = rotation }
                if let translation = value.first?.first?.translation {
                    // 2 本指の間の指の動きは足さない(つまんだだけで位置がずれないように)
                    let last = session.lastTranslation ?? (twoFingers ? translation : .zero)
                    if !twoFingers {
                        session.drag.width += translation.width - last.width
                        session.drag.height += translation.height - last.height
                    }
                    session.lastTranslation = translation
                }
                apply(size: size, force: false)
            }
            .onEnded { _ in
                apply(size: size, force: true)
                finish()
            }
    }

    /// クリップの出力タイムライン上の範囲
    private func range(of clip: Clip) -> ClosedRange<Double> {
        ClipFXTimeline.range(of: clip.id, in: project) ?? 0...max(0, clip.outputDuration)
    }

    /// 始める(合成の作り直しを止め、書く時刻と始めの値を決める)。再生位置がクリップの外なら、クリップの中へ動かす
    private func begin(_ clipID: UUID) -> Bool {
        guard let i = project.index(of: clipID) else { return false }
        let clip = project.clips[i]
        if player.isPlaying { player.pause() }
        let r = range(of: clip)
        // パネルの playheadOffset と同じ丸め方。ただしクリップの終わりちょうどには置かず、1 コマ手前まで
        // (終わりちょうどは次のクリップが映っている時刻。前はそこへ動かしていたので、点線の枠だけ動いて絵は動かず、
        // 見えないままキーだけが入っていた)
        let lastInside = max(0, clip.outputDuration - 1.0 / 30.0)
        let offset = min(max(player.currentTime - r.lowerBound, 0), lastInside)
        if player.currentTime < r.lowerBound || player.currentTime > r.lowerBound + offset + 0.0005 {
            player.seek(to: r.lowerBound + offset)
        }
        let source = min(max(clip.sourceTime(atOutputOffset: offset), clip.startTime), clip.endTime)
        // 再生位置にあるキー(出力の秒で比べる。パネルの keyAtPlayhead と同じ)
        let existing = clip.visibleKeyframes.first {
            abs(clip.outputOffset(atSourceTime: $0.time) - offset) < KeyframeEditing.sameTimeTolerance
        }
        session.isActive = true
        session.clipID = clipID
        session.keyTime = existing?.time ?? source
        session.existing = existing
        session.newKeyID = UUID()
        session.startKeyframes = clip.keyframes
        session.startValue = clip.keyframeValue(atSourceTime: session.keyTime)
        session.currentValue = session.startValue
        session.drag = .zero
        session.lastTranslation = nil
        session.magnify = 1
        session.rotate = 0
        session.rotateUnlocked = false
        session.snappedRotation = Self.snapTarget(near: session.startValue.rotation)
        session.centerSnapped = false
        session.scaleSnapped = abs(session.startValue.scale - 1) < 0.0005
        session.lastWrite = 0
        // 履歴は値が初めて変わる直前に記録する(apply)。触れただけなら記録せず、「やり直す」も消さない
        session.historyRecorded = false
        player.beginInteraction(cancelPendingRebuild: true)
        return true
    }

    private func apply(size: CGSize, force: Bool) {
        guard session.isActive, let clipID = session.clipID, let i = project.index(of: clipID) else { return }
        let now = CFAbsoluteTimeGetCurrent()
        guard force || now - session.lastWrite >= Self.minWriteInterval else { return }
        session.lastWrite = now

        let canvas = canvasRect(in: size)
        guard canvas.width > 0, canvas.height > 0 else { return }
        var value = session.startValue

        // 位置(キャンバスの比率。映像の中央の近くは吸い付く)
        var cx = session.startValue.center.x + Double(session.drag.width / canvas.width)
        var cy = session.startValue.center.y + Double(session.drag.height / canvas.height)
        var snapped = false
        if session.drag != .zero {
            if abs(cx - 0.5) * Double(canvas.width) < Double(Self.centerSnapDistance) { cx = 0.5; snapped = true }
            if abs(cy - 0.5) * Double(canvas.height) < Double(Self.centerSnapDistance) { cy = 0.5; snapped = true }
        }
        if snapped, !session.centerSnapped { UISelectionFeedbackGenerator().selectionChanged() }
        session.centerSnapped = snapped
        // スライダーと同じ範囲(中心から ±1 画面分)
        value.center = NormalizedPoint(x: min(max(cx, -0.5), 1.5), y: min(max(cy, -0.5), 1.5))

        // 大きさ(1 倍の近くは吸い付く)
        var scale = session.startValue.scale * Double(session.magnify)
        let scaleSnapped = session.magnify != 1 && abs(scale - 1) < 0.03
        if scaleSnapped {
            scale = 1
            if !session.scaleSnapped { UISelectionFeedbackGenerator().selectionChanged() }
        }
        session.scaleSnapped = scaleSnapped
        value.scale = min(max(scale, Self.scaleRange.lowerBound), Self.scaleRange.upperBound)

        // 角度
        value.rotation = rotationWithSnap(start: session.startValue.rotation, delta: session.rotate)

        session.currentValue = value
        // 再生位置にキーが無く、値も始めたときのままなら、キーは作らない(始めたときの列に戻す)。
        // 前は 2 本指を置いただけ・少し動かして元に吸い付いただけでも、キーと「元に戻す」の 1 手が増えていた
        let unchanged = session.existing == nil
            && value.center == session.startValue.center
            && abs(value.scale - session.startValue.scale) < 1e-9
            && abs(value.rotation - session.startValue.rotation) < 1e-9
        let keys = unchanged
            ? session.startKeyframes
            : Self.writing(value, at: session.keyTime, replacing: session.existing,
                           newID: session.newKeyID, in: session.startKeyframes)
        guard project.clips[i].keyframes != keys else { return }
        if !session.historyRecorded {
            history.record(project)
            session.historyRecorded = true
        }
        project.clips[i].keyframes = keys
        liveValue = value
        let clip = project.clips[i]
        if let track = ClipKeyframeTrack(clip: clip,
                                         reversedActive: !clip.isStill && clip.isReversed && clip.reversedURL != nil) {
            player.setLiveClipKeyframes(track, for: clipID)
        }
    }

    private func finish() {
        guard session.isActive else { return }
        session.isActive = false
        session.lastTranslation = nil
        liveValue = nil
        player.endInteraction()
    }

    // MARK: - 書き込み

    /// keys に、元素材上の秒 time のキーとして value を書く(existing があれば id・イージングを引き継いで置き換える)。
    /// 0.05 秒以内のキーも同じ時刻とみなして置き換える(パネルの edit と同じ)
    static func writing(_ value: KeyframeInterpolator.Value, at time: Double, replacing existing: Keyframe?,
                        newID: UUID, in keys: [Keyframe]) -> [Keyframe] {
        var out = keys
        var key = Keyframe(time: time,
                           center: value.center,
                           scale: value.scale,
                           rotation: value.rotation,
                           opacity: value.opacity)
        if let existing {
            key.id = existing.id
            key.easing = existing.easing
            out.removeAll { $0.id == existing.id }
        } else {
            // 新しく作るキーは、1 回の操作の間ずっと同じ id にする
            key.id = newID
        }
        out.append(key)
        out.sort { $0.time < $1.time }
        return out
    }

    // MARK: - 角度の吸い付き

    /// ちょうど 0 / ±90 / ±180 にあるならその角度(吸い付き済みとして扱う)
    private static func snapTarget(near rotation: Double) -> Double? {
        [-180.0, -90.0, 0.0, 90.0, 180.0].first { abs(rotation - $0) < 0.001 }
    }

    /// 6° 未満は無視し(一度超えたら以後は指に付いてくる)、0 / ±90 / ±180 の 4° 以内は吸い付く。
    /// 角度は回した向きのまま持つ(−180…180 に折り返さない。キーの間は角度をそのまま足し引きして動かすので、
    /// 折り返すと、時計回りに半回転させたのに再生では反対向きに回っていた)。範囲はスライダーと同じ ±180 まで
    private func rotationWithSnap(start: Double, delta: Double) -> Double {
        let base = min(max(start, -180), 180)
        if !session.rotateUnlocked {
            if abs(delta) < Self.rotationDeadZone { return base }
            session.rotateUnlocked = true
        }
        var rotation = min(max(base + delta, -180), 180)
        var snapped: Double? = nil
        for target in [-180.0, -90.0, 0.0, 90.0, 180.0] where abs(rotation - target) < Self.rotationSnap {
            rotation = target
            snapped = rotation
        }
        if let snapped, snapped != session.snappedRotation {
            UISelectionFeedbackGenerator().selectionChanged()
        }
        session.snappedRotation = snapped
        // スライダーと同じ範囲
        return min(max(rotation, -180), 180)
    }
}

/// 動かせる映像の枠(作品の枠を、再生位置のキーの位置・大きさ・角度で動かした形)の点線。
/// 再生位置を読むので別の View にして、時刻が進んでもプレビュー全体を描き直さない
private struct ClipKeyframeOutline: View {
    let project: EditorProject
    let player: PlayerController
    let clipID: UUID
    /// 動かしている途中の値(nil なら再生位置の値)
    let liveValue: KeyframeInterpolator.Value?
    let canvas: CGRect

    var body: some View {
        if canvas.width > 0, canvas.height > 0, let clip = project.clips.first(where: { $0.id == clipID }) {
            if let liveValue {
                outline(liveValue)
            } else if clip.keyframes.isEmpty {
                outline(ClipKeyframeTrack.identity)
            } else {
                let prepared = Clip.PreparedPlayback(clip)
                let start = ClipFXTimeline.range(of: clip.id, in: project)?.lowerBound ?? 0
                EditorPlaybackContent(player: player) { time, _ in
                    let source = prepared.clampedSource(timelineTime: time, start: start)
                    outline(prepared.keyframeValue(atSourceTime: source))
                }
            }
        }
    }

    @ViewBuilder
    private func outline(_ value: KeyframeInterpolator.Value) -> some View {
        let transform = ClipFramingMath.keyframeTransform(value, canvas: canvas)
            let corners = [
                CGPoint(x: canvas.minX, y: canvas.minY),
                CGPoint(x: canvas.maxX, y: canvas.minY),
                CGPoint(x: canvas.maxX, y: canvas.maxY),
                CGPoint(x: canvas.minX, y: canvas.maxY),
            ].map { $0.applying(transform) }
            ZStack {
                Path { path in
                    path.addLines(corners)
                    path.closeSubpath()
                }
                .stroke(Color.white.opacity(0.9), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                // 映像の中央の十字(位置の目安)
                let center = CGPoint(x: canvas.midX, y: canvas.midY).applying(transform)
                Path { path in
                    path.move(to: CGPoint(x: center.x - 8, y: center.y))
                    path.addLine(to: CGPoint(x: center.x + 8, y: center.y))
                    path.move(to: CGPoint(x: center.x, y: center.y - 8))
                    path.addLine(to: CGPoint(x: center.x, y: center.y + 8))
                }
                .stroke(Color.white.opacity(0.9), lineWidth: 1.5)
            }
                .shadow(color: .black.opacity(0.5), radius: 1)
        }
    }
