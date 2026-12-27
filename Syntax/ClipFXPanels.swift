import SwiftUI
import UIKit
import AVFoundation
import UniformTypeIdentifiers
import Observation

// =====================================================================
// 第3弾: クリップの効果のための下部パネル
//   - EditorTransitionPanel    : トランジション(種類・長さ・全クリップに適用)
//   - EditorClipAnimationPanel : イン・アウトのアニメーション
//   - EditorGeometryPanel      : 切り抜き / 回転 / 反転 / ズーム
//   - EditorSpeedCurvePanel    : 速度カーブ(プリセット + ドラッグできるグラフ)
//   - EditorAudioEffectsPanel  : 音声効果(EQ・ピッチ・ボイス・ノイズ低減)。0.6 秒待ってから処理
//   - EditorBeatDetectPanel    : ビート検出(マーカー追加 / ビートで分割)
//   - EditorHSLPanel           : HSL(8 つの色相帯)
//   - EditorLUTPanel           : LUT(.cube の読み込みと強さ)
//   - EditorColorMatchPanel    : 色合わせ(基準クリップを選ぶ)
//   - ScopeSheetView           : スコープ(ヒストグラム・波形)
//   - ClipFXProgressOverlay    : 逆再生・フリーズなどの進捗表示
// =====================================================================

// MARK: - 進捗表示

/// 逆再生の作成・フリーズフレーム・音声抽出などの進み具合
struct ClipFXProgress: Equatable {
    var title: String
    /// 0...1。nil なら不定(くるくる)
    var fraction: Double?
    /// カードの真ん中で動くロボット(既定は作業中の 3 体。中だるみチェックは判定する 3 体)
    var robot: RobotAnimation = .workshop
}

/// 画面全体を覆う進捗表示(キャンセルつき)
struct ClipFXProgressOverlay: View {
    let progress: ClipFXProgress
    let onCancel: (() -> Void)?

    var body: some View {
        ZStack {
            Color.black.opacity(0.55)
                .ignoresSafeArea()
            // AI が見ているコマと、ロボットの作業のアニメーション(AIWorkingOverlay.swift)。上に空きがあればネイティブ広告
            WorkingCardWithAd { inlineAd in
                AIWorkingCard(progress: progress, inlineAd: inlineAd, onCancel: onCancel)
            }
        }
    }
}

// MARK: - タイムライン計算の補助

enum ClipFXTimeline {
    /// クリップの出力タイムライン上の範囲(トランジションの重なりを考慮)
    static func range(of clipID: UUID, in project: EditorProject) -> ClosedRange<Double>? {
        let layout = CompositionBuilder.timelineLayout(for: project.snapshot())
        if let placement = layout.first(where: { $0.clipID == clipID }) {
            return placement.start...max(placement.start, placement.end)
        }
        guard let start = project.clipTimelineStart(id: clipID),
              let clip = project.clips.first(where: { $0.id == clipID }) else { return nil }
        return start...(start + clip.outputDuration)
    }

    /// 元素材上の時刻 → クリップ先頭からの出力秒(速度・速度カーブを考慮)。
    /// 実際の再生(CompositionBuilder.speedPlan)と同じ区間で変換する Clip.outputOffset を使う
    /// (前は 256 区間の端数を捨てた別の計算で、速度カーブのクリップではマーカーが拍から最大 0.5 秒ずれていた)
    static func outputOffset(sourceTime: Double, clip: Clip) -> Double {
        clip.outputOffset(atSourceTime: sourceTime)
    }

    /// 画面に出る元の動画の秒 → クリップ先頭からの出力秒。逆再生のクリップは鏡に映した位置(終わりのコマが先頭に出る)
    static func outputOffset(shownSourceTime shown: Double, clip: Clip) -> Double {
        let reversed = clip.isReversed && clip.reversedURL != nil
        return clip.outputOffset(atSourceTime: reversed ? clip.startTime + clip.endTime - shown : shown)
    }

    /// クリップ先頭からの出力秒 → 画面に出ている元の動画の秒(outputOffset(shownSourceTime:) の逆)
    static func shownSourceTime(outputOffset offset: Double, clip: Clip) -> Double {
        let source = clip.sourceTime(atOutputOffset: offset)
        let reversed = clip.isReversed && clip.reversedURL != nil
        return reversed ? clip.startTime + clip.endTime - source : source
    }
}

/// 操作の下に出す 1 行の説明(やさしい言葉で)
struct ClipFXHint: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(VM.Palette.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

func clipFXSeconds(_ value: Double) -> String {
    String(localized: "\(String(format: "%.1f", value)) 秒")
}

private func clipFXPercent(_ value: Double) -> String {
    "\(Int((value * 100).rounded()))%"
}

// MARK: - トランジション

struct EditorTransitionPanel: View {
    let project: EditorProject
    @Binding var clip: Clip
    var player: PlayerController? = nil

    @State private var showApplyAllConfirm = false

    private var isLast: Bool { project.clips.last?.id == clip.id }

    /// 前後のクリップの出力長の半分まで(種類ごとの上限まで。最大 8 秒)
    private var maxDuration: Double {
        let typeLimit = clip.transition.type.maxDuration
        guard let i = project.index(of: clip.id) else { return typeLimit }
        var limit = clip.outputDuration / 2
        if i + 1 < project.clips.count {
            limit = min(limit, project.clips[i + 1].outputDuration / 2)
        }
        return max(0.2, min(typeLimit, limit))
    }

    /// トランジションを変えると出力の長さが変わるので、字幕・テキストなどが同じ元素材の位置に付いたままになるよう前後で配置を直す
    private var transition: Binding<ClipTransition> {
        Binding(get: { clip.transition },
                set: { newValue in
                    let layout = project.captureClipLayout()
                    var value = newValue
                    // 上限の短い種類に変えたら、長さもその上限まで縮める
                    value.duration = min(value.duration, value.type.maxDuration)
                    // パネルで変えたものは話を消さないつなぎ方にする(前のプロジェクトのトランジションも、変えたらこちら)
                    value.keepsContent = true
                    clip.transition = value
                    project.rippleTimelineItems(from: layout)
                })
    }

    var body: some View {
        // 最後のクリップには次のクリップが無いので、何も変えられない。「全クリップに適用」も押せなくする
        // (前は押せて、最後のクリップの設定=ふつうは「なし」を全クリップへ写し、付けたトランジションを全部消していた)
        let isNone = clip.transition.type == .none
        VStack(alignment: .leading, spacing: 14) {
            if isLast {
                Text("最後のクリップには設定できません")
                    .font(.caption)
                    .foregroundStyle(VM.Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 6) {
                EditorSectionTitle(title: String(localized: "種類"))
                TransitionTypePicker(selection: transition.type)
            }
            .disabled(isLast)
            .opacity(isLast ? 0.4 : 1)

            EditorSliderRow(title: String(localized: "長さ"),
                            value: transition.duration,
                            range: 0.2...clip.transition.type.maxDuration,
                            display: clipFXSeconds(clip.transition.duration))
                .disabled(isLast || isNone)
                .opacity(isLast || isNone ? 0.4 : 1)

            if !isLast, clip.transition.duration > maxDuration + 0.001 {
                Text("※ 前後のクリップが短いため、実際には最大 \(clipFXSeconds(maxDuration)) になります")
                    .font(.caption)
                    .foregroundStyle(VM.Palette.textSecondary)
            }

            if !isLast, !isNone, clip.transition.keepsContent {
                Text("切り替わりの前後の映像を使うので、つなぎ目の話は消えません。")
                    .font(.caption)
                    .foregroundStyle(VM.Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                // 端を切っていないクリップは、のりしろの映像が無い分だけ端のコマを止めて埋める(CompositionBuilder.insertHandle)
                Text("端を切っていないクリップは、切り替わりに使う映像が足りない分だけ、端のコマが止まって見えます。")
                    .font(.caption)
                    .foregroundStyle(VM.Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                EditorChip(title: String(localized: "リセット"), isSelected: false) {
                    transition.wrappedValue = ClipTransition()
                }
                .disabled(isLast || isNone)
                .opacity(isLast || isNone ? 0.4 : 1)
                Spacer()
                // 「なし」のまま押すと、付けたトランジションが全部消える。名前と確認の文でそれを伝える
                EditorPillButton(title: isNone ? String(localized: "全クリップを「なし」にする") : String(localized: "全クリップに適用"),
                                 systemImage: "square.stack.3d.down.right", prominent: true) {
                    showApplyAllConfirm = true
                }
                .disabled(isLast)
                .opacity(isLast ? 0.4 : 1)
            }
        }
        .padding(.top, 6)
        // 選んでいる間は、切り替わりの 2 秒前から 2 秒後までをプレビューで繰り返し再生する
        .onAppear { updateLoop() }
        .onChange(of: clip.transition) { _, _ in updateLoop() }
        .onChange(of: player?.duration ?? 0) { _, _ in updateLoop() }
        .onDisappear { player?.stopLoop() }
        .confirmationDialog(isNone
                                ? String(localized: "すべてのクリップのトランジションを「なし」に戻しますか?")
                                : String(localized: "このトランジションをすべてのクリップに使いますか?"),
                            isPresented: $showApplyAllConfirm,
                            titleVisibility: .visible) {
            Button(isNone ? String(localized: "すべて「なし」にする") : String(localized: "全クリップに適用"),
                   role: isNone ? .destructive : nil) {
                applyTransitionToAll()
            }
            Button("キャンセル", role: .cancel) {}
        }
    }

    /// このクリップのトランジションを全クリップへ写す(「なし」なら全部消える)
    private func applyTransitionToAll() {
        var value = clip.transition
        value.keepsContent = true
        let layout = project.captureClipLayout()
        for i in project.clips.indices {
            project.clips[i].transition = value
        }
        project.rippleTimelineItems(from: layout)
    }
}

extension EditorTransitionPanel {
    /// 切り替わり(重なり)の 2 秒前〜2 秒後
    private var loopRange: ClosedRange<Double>? {
        guard !isLast else { return nil }
        let snapshot = project.snapshot()
        let layout = CompositionBuilder.timelineLayout(for: snapshot)
        guard let i = layout.firstIndex(where: { $0.clipID == clip.id }), i + 1 < layout.count else { return nil }
        let cutEnd = layout[i].end
        let cutStart = layout[i + 1].start
        let lower = max(0, min(cutStart, cutEnd) - 2)
        let upper = max(cutStart, cutEnd) + 2
        return lower...upper
    }

    fileprivate func updateLoop() {
        guard let player else { return }
        if let range = loopRange {
            player.startLoop(range)
        } else {
            player.stopLoop()
        }
    }
}

// MARK: - イン / アウトの切り替え(アニメーション・オーバーレイのトランジション共通)

/// 「イン / アウト」のどちらを見せているか
enum EditorInOutSide: Hashable {
    case enter
    case exit
}

/// 上の「イン / アウト」の切り替え。種類と長さは選んだ側の 1 組だけ見せる
struct EditorInOutPicker: View {
    @Binding var side: EditorInOutSide

    var body: some View {
        Picker("", selection: $side) {
            Text("イン").tag(EditorInOutSide.enter)
            Text("アウト").tag(EditorInOutSide.exit)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }
}

// MARK: - アニメーション(クリップ)

struct EditorClipAnimationPanel: View {
    @Binding var clip: Clip
    /// 選んでいる間、イン(アウト)の前後をプレビューで繰り返すために使う(無ければ繰り返さない)
    var project: EditorProject? = nil
    var player: PlayerController? = nil

    @State private var side: EditorInOutSide = .enter

    /// いま選んでいる側(イン / アウト)の種類
    private var type: Binding<ClipAnimationType> {
        Binding(get: { side == .enter ? clip.animation.inType : clip.animation.outType },
                set: { newValue in
                    if side == .enter {
                        clip.animation.inType = newValue
                    } else {
                        clip.animation.outType = newValue
                    }
                })
    }

    /// いま選んでいる側(イン / アウト)の長さ
    private var duration: Binding<Double> {
        Binding(get: { side == .enter ? clip.animation.inDuration : clip.animation.outDuration },
                set: { newValue in
                    if side == .enter {
                        clip.animation.inDuration = newValue
                    } else {
                        clip.animation.outDuration = newValue
                    }
                })
    }

    var body: some View {
        let isNone = type.wrappedValue == .none
        VStack(alignment: .leading, spacing: 14) {
            EditorInOutPicker(side: $side)

            ClipAnimationPicker(selection: type, isOut: side == .exit)

            EditorSliderRow(title: String(localized: "長さ"),
                            value: duration,
                            range: 0.1...2.0,
                            display: clipFXSeconds(duration.wrappedValue))
                .disabled(isNone)
                .opacity(isNone ? 0.4 : 1)

            HStack {
                Spacer()
                EditorChip(title: String(localized: "リセット"), isSelected: false) {
                    clip.animation = ClipAnimation()
                }
                .disabled(clip.animation.isIdentity)
                .opacity(clip.animation.isIdentity ? 0.4 : 1)
            }
        }
        .padding(.top, 6)
        // 選んでいる間は、イン(アウト)の動きの前後をプレビューで繰り返し再生する
        .onAppear { updateLoop() }
        .onChange(of: side) { _, _ in updateLoop() }
        .onChange(of: clip.animation) { _, _ in updateLoop() }
        .onDisappear { player?.stopLoop() }
    }

    /// イン: クリップの頭の 0.5 秒前〜動きの 1 秒後 / アウト: 動きの 1 秒前〜クリップの終わりの 0.5 秒後
    private var loopRange: ClosedRange<Double>? {
        guard let project, let range = ClipFXTimeline.range(of: clip.id, in: project) else { return nil }
        if side == .enter {
            let start = range.lowerBound
            return max(0, start - 0.5)...(start + clip.animation.inDuration + 1)
        }
        let end = range.upperBound
        return max(0, end - clip.animation.outDuration - 1)...(end + 0.5)
    }

    private func updateLoop() {
        guard let player else { return }
        if let range = loopRange {
            player.startLoop(range)
        } else {
            player.stopLoop()
        }
    }
}

// MARK: - 切り抜き / 回転

struct EditorGeometryPanel: View {
    @Binding var clip: Clip
    /// 作品の縦横比(幅 ÷ 高さ。分からないときは 0)と、作品の収め方。指の案内を出し分けるのに使う
    var canvasAspect: Double = 0
    var scaling: ScalingMode = .fit

    private enum CropPreset: String, CaseIterable, Identifiable {
        case free, square, portrait4x5, portrait9x16, landscape16x9, landscape4x3, portrait3x4
        var id: String { rawValue }
        var title: String {
            switch self {
            case .free: return String(localized: "なし")
            case .square: return "1:1"
            case .portrait4x5: return "4:5"
            case .portrait9x16: return "9:16"
            case .landscape16x9: return "16:9"
            case .landscape4x3: return "4:3"
            case .portrait3x4: return "3:4"
            }
        }
        /// 幅 / 高さ。free は nil
        var aspect: Double? {
            switch self {
            case .free: return nil
            case .square: return 1
            case .portrait4x5: return 4.0 / 5.0
            case .portrait9x16: return 9.0 / 16.0
            case .landscape16x9: return 16.0 / 9.0
            case .landscape4x3: return 4.0 / 3.0
            case .portrait3x4: return 3.0 / 4.0
            }
        }
    }

    /// 回転後の元映像のサイズ
    private var rotatedSourceSize: CGSize {
        let s = clip.displaySize
        if clip.geometry.rotationQuarterTurns % 2 == 1 {
            return CGSize(width: s.height, height: s.width)
        }
        return s
    }

    /// 回転後の映像の中央から、指定の縦横比で最大の範囲
    private func cropRect(for preset: CropPreset) -> NormalizedRect {
        guard let aspect = preset.aspect else { return .full }
        let src = rotatedSourceSize
        guard src.width > 0, src.height > 0 else { return .full }
        let srcAspect = Double(src.width / src.height)
        var w = 1.0
        var h = 1.0
        if srcAspect > aspect {
            w = aspect / srcAspect
        } else {
            h = srcAspect / aspect
        }
        return NormalizedRect(x: (1 - w) / 2, y: (1 - h) / 2, width: w, height: h)
    }

    private func isSelected(_ preset: CropPreset) -> Bool {
        let target = cropRect(for: preset)
        let c = clip.geometry.crop
        let tolerance = 0.005
        return abs(c.x - target.x) <= tolerance && abs(c.y - target.y) <= tolerance
            && abs(c.width - target.width) <= tolerance && abs(c.height - target.height) <= tolerance
    }

    private var rotationText: String {
        "\((clip.geometry.rotationQuarterTurns % 4) * 90)°"
    }

    /// プレビューの指でできることの案内。できないことは書かない
    /// (前は自動リフレームを使っているクリップや、動かす余地が無いときにも「ドラッグで映す位置」と出ていて、
    /// ドラッグしても何も起きなかった)
    private var fingerHint: String {
        if clip.reframe.isActive {
            return String(localized: "オートリフレームを使っている間は、映す位置は自動で決まります(指では動かせません)")
        }
        if canvasAspect > 0 {
            let window = ClipFramingMath.visibleWindow(
                clip.geometry,
                source: ClipFramingMath.sourceSize(of: clip),
                canvasAspect: ClipFramingMath.paneAspect(clip.geometry, canvasAspect: canvasAspect),
                scaling: ClipFramingMath.paneScaling(clip.geometry, scaling: scaling))
            // 元の絵が全部映っている間は、ずらす余地が無い
            if window.width > 0.999, window.height > 0.999 {
                return String(localized: "2本指で大きくすると、ドラッグで映す位置を動かせます")
            }
        }
        return String(localized: "ドラッグで映す位置・2本指でズーム")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            EditorFingerHint(text: fingerHint)

            // 回転・反転
            VStack(alignment: .leading, spacing: 6) {
                EditorSectionTitle(title: String(localized: "回転・反転"))
                HStack(spacing: 8) {
                    EditorPillButton(title: String(localized: "左へ90°"), systemImage: "rotate.left") {
                        clip.geometry.rotationQuarterTurns = (clip.geometry.rotationQuarterTurns + 3) % 4
                    }
                    EditorPillButton(title: String(localized: "右へ90°"), systemImage: "rotate.right") {
                        clip.geometry.rotationQuarterTurns = (clip.geometry.rotationQuarterTurns + 1) % 4
                    }
                    Spacer()
                }
                HStack(spacing: 8) {
                    EditorChip(title: String(localized: "左右反転"), isSelected: clip.geometry.flipHorizontal) {
                        clip.geometry.flipHorizontal.toggle()
                    }
                    EditorChip(title: String(localized: "上下反転"), isSelected: clip.geometry.flipVertical) {
                        clip.geometry.flipVertical.toggle()
                    }
                    Spacer()
                }
            }

            // 切り抜き
            VStack(alignment: .leading, spacing: 6) {
                EditorSectionTitle(title: String(localized: "クロップ"))
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(CropPreset.allCases) { preset in
                            EditorChip(title: preset.title, isSelected: isSelected(preset)) {
                                clip.geometry.crop = cropRect(for: preset)
                            }
                        }
                    }
                }
            }

            // ズーム・位置(プレビューのドラッグ・ピンチで決めるので、数値は畳んでおく)
            EditorNumbersDisclosure {
                EditorSliderRow(title: String(localized: "ズーム"),
                                value: $clip.geometry.zoom,
                                range: 1...4,
                                display: String(format: "%.2fx", clip.geometry.zoom))
                EditorSliderRow(title: String(localized: "横位置"),
                                value: $clip.geometry.offsetX,
                                range: -0.5...0.5,
                                display: String(format: "%+.2f", clip.geometry.offsetX))
                EditorSliderRow(title: String(localized: "縦位置"),
                                value: $clip.geometry.offsetY,
                                range: -0.5...0.5,
                                display: String(format: "%+.2f", clip.geometry.offsetY))
            }

            HStack {
                Spacer()
                EditorChip(title: String(localized: "リセット"), isSelected: false) {
                    // V2 と並べた置き場所は残す(オーバーレイのパネルの「元に戻す」で戻す)
                    var reset = ClipGeometry()
                    reset.canvasFrame = clip.geometry.canvasFrame
                    clip.geometry = reset
                }
                .disabled(clip.geometry.isIdentity)
                .opacity(clip.geometry.isIdentity ? 0.4 : 1)
            }
        }
        .padding(.top, 6)
    }
}

// MARK: - 速度カーブ

struct EditorSpeedCurvePanel: View {
    let project: EditorProject
    @Binding var clip: Clip

    private let presets: [(title: String, curve: SpeedCurve)] = [
        (String(localized: "速く→ゆっくり→速く"), SpeedCurve.montage),
        (String(localized: "途中をスローに"), SpeedCurve.hero),
        (String(localized: "一瞬だけ止まる"), SpeedCurve.bullet),
        (String(localized: "始めだけ速く"), SpeedCurve.flashIn),
        (String(localized: "終わりだけ速く"), SpeedCurve.flashOut)
    ]

    /// グラフを動かしている間の控え(EditorPanels.swift の SpeedTrialBase)
    @State private var trial: SpeedTrialBase? = nil

    /// カーブを変えるとクリップの長さが変わるので、キャプション・テキストなどを同じ素材の位置に付けたまま動かす
    /// (EditorProject.captureClipLayout / rippleTimelineItems。TimelineRipple.swift)。
    /// 毎回このパネルで最初に変える直前の状態から計算し直す(点を一瞬上げて戻しても、短い字幕などが消えたままにならない)
    private func setCurve(_ curve: SpeedCurve) {
        trial = SpeedTrialBase.apply(trial, project: project, clipID: clip.id) { $0.speedCurve = curve }
    }

    private var enabledBinding: Binding<Bool> {
        Binding<Bool>(
            get: { clip.speedCurve.enabled },
            set: { newValue in
                var curve = clip.speedCurve
                curve.enabled = newValue
                if newValue, curve.points.count < 3 {
                    // 等速(2点)から始めるときは、ドラッグできるよう 5 点に増やす。
                    // 「速度」パネルで一定の速さ(2x など)にしていたら、その速さから始める(前は 1x から始まり、長さが急に変わっていた)
                    var probe = curve
                    probe.enabled = true
                    let flat = curve.points.allSatisfy { abs($0.speed - 1) < 0.0001 }
                    let startSpeed = min(max(clip.speed, 0.1), 10)
                    curve.points = [0, 0.25, 0.5, 0.75, 1].map {
                        SpeedPoint(position: $0, speed: flat ? startSpeed : probe.speed(at: $0))
                    }
                }
                setCurve(curve)
            }
        )
    }

    private var pointsBinding: Binding<[SpeedPoint]> {
        Binding<[SpeedPoint]>(
            get: { clip.speedCurve.points },
            set: { newValue in
                var curve = clip.speedCurve
                curve.points = newValue
                setCurve(curve)
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Toggle(isOn: enabledBinding) {
                Label("タイムリマップを使う", systemImage: "waveform.path.ecg")
                    .font(.subheadline)
            }
            .tint(VM.Palette.accent)

            VStack(alignment: .leading, spacing: 6) {
                EditorSectionTitle(title: String(localized: "おすすめの変え方"))
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(presets, id: \.title) { preset in
                            EditorChip(title: preset.title,
                                       isSelected: clip.speedCurve.enabled && clip.speedCurve.points == preset.curve.points) {
                                var curve = preset.curve
                                curve.smoothSlow = clip.speedCurve.smoothSlow
                                setCurve(curve)
                            }
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                EditorSectionTitle(title: String(localized: "速度グラフ"))
                SpeedCurveGraphView(points: pointsBinding, isEnabled: clip.speedCurve.enabled)
            }

            // 下の「スロー(なめらか)」を使っている間は、こちらは合成で使われない(CompositionBuilder)。入れても変わらないので押せなくして理由を出す
            Toggle("前後のコマを重ねてなめらかに(すぐ使える)", isOn: $clip.speedCurve.smoothSlow)
                .font(.subheadline)
                .tint(VM.Palette.accent)
                .disabled(!clip.speedCurve.enabled || clip.flowSlow.enabled)
                .opacity(clip.speedCurve.enabled && !clip.flowSlow.enabled ? 1 : 0.4)
            if clip.flowSlow.enabled {
                ClipFXHint(text: String(localized: "「スロー(なめらか)」を使っている間は使われません"))
            }

            // 間のコマを作るなめらかスロー(FlowSlowControls.swift)
            EditorFlowSlowSection(project: project, clip: $clip)

            HStack {
                Text("長さ \(MediaTimeText.precise(clip.trimmedDuration)) → \(MediaTimeText.precise(clip.outputDuration))")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(VM.Palette.textSecondary)
                Spacer()
                EditorChip(title: String(localized: "リセット"), isSelected: false) {
                    setCurve(SpeedCurve())
                }
                .disabled(!clip.speedCurve.enabled)
                .opacity(clip.speedCurve.enabled ? 1 : 0.4)
            }
        }
        .padding(.top, 6)
    }
}

/// 速度カーブのグラフ(Canvas)。点をドラッグして速度(縦・対数)と位置(横)を変える
struct SpeedCurveGraphView: View {
    @Binding var points: [SpeedPoint]
    let isEnabled: Bool

    @State private var dragIndex: Int? = nil

    private let minSpeed = 0.1
    private let maxSpeed = 10.0
    private let inset: CGFloat = 12

    private func yFraction(_ speed: Double) -> CGFloat {
        let s = min(max(speed, minSpeed), maxSpeed)
        return CGFloat((log(s) - log(minSpeed)) / (log(maxSpeed) - log(minSpeed)))
    }

    private func speed(forYFraction f: CGFloat) -> Double {
        let t = Double(min(max(f, 0), 1))
        return exp(log(minSpeed) + t * (log(maxSpeed) - log(minSpeed)))
    }

    private func location(of point: SpeedPoint, in size: CGSize) -> CGPoint {
        let w = max(size.width - inset * 2, 1)
        let h = max(size.height - inset * 2, 1)
        return CGPoint(x: inset + CGFloat(min(max(point.position, 0), 1)) * w,
                       y: inset + (1 - yFraction(point.speed)) * h)
    }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            Canvas { context, _ in
                let w = max(size.width - inset * 2, 1)
                let h = max(size.height - inset * 2, 1)

                // 目安の横線
                for guide in [0.25, 0.5, 1.0, 2.0, 4.0] {
                    let y = inset + (1 - yFraction(guide)) * h
                    var line = Path()
                    line.move(to: CGPoint(x: inset, y: y))
                    line.addLine(to: CGPoint(x: inset + w, y: y))
                    let isUnit = guide == 1.0
                    context.stroke(line,
                                   with: .color(VM.Palette.ink.opacity(isUnit ? 0.35 : 0.12)),
                                   style: StrokeStyle(lineWidth: 1, dash: isUnit ? [] : [3, 3]))
                    let label = Text(String(format: guide < 1 ? "%.2gx" : "%.0fx", guide))
                        .font(.system(size: 9))
                        .foregroundStyle(VM.Palette.textSecondary)
                    context.draw(label, at: CGPoint(x: inset + w - 2, y: y - 6), anchor: .trailing)
                }

                // 折れ線
                var path = Path()
                for (i, point) in points.enumerated() {
                    let loc = location(of: point, in: size)
                    if i == 0 { path.move(to: loc) } else { path.addLine(to: loc) }
                }
                context.stroke(path, with: .color(isEnabled ? VM.Palette.ink : Color.gray), lineWidth: 2)

                // 点
                for (i, point) in points.enumerated() {
                    let loc = location(of: point, in: size)
                    let r: CGFloat = dragIndex == i ? 9 : 7
                    let circle = Path(ellipseIn: CGRect(x: loc.x - r, y: loc.y - r, width: r * 2, height: r * 2))
                    context.fill(circle, with: .color(dragIndex == i ? VM.Palette.accent : VM.Palette.ink))
                    context.stroke(circle, with: .color(VM.Palette.onInk.opacity(0.6)), lineWidth: 1)
                    let speedLabel = Text(String(format: "%.2gx", point.speed))
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(VM.Palette.ink)
                    context.draw(speedLabel, at: CGPoint(x: loc.x, y: loc.y - 14), anchor: .center)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { value in
                        handleDrag(value.location, size: size)
                    }
                    .onEnded { _ in
                        dragIndex = nil
                    }
            )
        }
        .frame(height: 150)
        .background(VM.Palette.surfaceRaised, in: RoundedRectangle(cornerRadius: VM.Radius.adjusted(10)))
        .opacity(isEnabled ? 1 : 0.4)
        .disabled(!isEnabled)
    }

    private func handleDrag(_ loc: CGPoint, size: CGSize) {
        if dragIndex == nil {
            var best: Int? = nil
            var bestDistance = CGFloat.greatestFiniteMagnitude
            for (i, point) in points.enumerated() {
                let p = location(of: point, in: size)
                let d = hypot(loc.x - p.x, loc.y - p.y)
                if d < bestDistance {
                    bestDistance = d
                    best = i
                }
            }
            guard let best, bestDistance <= 40 else { return }
            dragIndex = best
        }
        guard let i = dragIndex, points.indices.contains(i) else { return }
        let w = max(size.width - inset * 2, 1)
        let h = max(size.height - inset * 2, 1)
        var point = points[i]
        let yf = 1 - (loc.y - inset) / h
        point.speed = (speed(forYFraction: yf) * 100).rounded() / 100
        if i > 0 && i < points.count - 1 {
            let lower = points[i - 1].position + 0.02
            let upper = points[i + 1].position - 0.02
            let x = Double((loc.x - inset) / w)
            point.position = min(max(x, lower), max(lower, upper))
        } else if i == 0 {
            point.position = 0
        } else {
            point.position = 1
        }
        points[i] = point
    }
}

// MARK: - 音声効果(クリップ / ナレーション共通)

/// EQ・ピッチ・ボイスプリセット・ノイズ低減。
/// スライダーはローカルの下書きを動かし、0.6 秒止まったら AudioEffectsRenderer で処理してから
/// 本体(Binding)に書き込む(書き込みで再生プレビューが作り直される)。
struct EditorAudioEffectsPanel: View {
    /// 「音をきれいに」だけを出すか、声の変化・EQ なども出すか
    enum Part {
        case all, clean
    }

    var part = Part.all
    /// 処理する音声ファイル(クリップの url / ナレーションの url)
    let url: URL
    let itemID: UUID
    let name: String
    @Binding var effects: AudioEffects
    /// ✕ / 元に戻す で開いたときの状態に戻されたか(restoreCount)を見るため。無ければ閉じるときにそのまま反映する
    var project: EditorProject? = nil
    /// パネルを閉じたあとの反映が失敗したときに知らせる(閉じたパネルの中には出せないので、呼び出し側でトーストにする)
    var onBackgroundError: ((String) -> Void)? = nil

    @State private var draft = AudioEffects()
    @State private var didLoad = false
    @State private var isProcessing = false
    @State private var errorText: String?
    /// 「音をきれいに」で、消す雑音が無かった
    @State private var hadNoNoise = false
    @State private var debounceTask: Task<Void, Never>?
    /// 最後に頼んだ反映の番号(古い反映が終わっても「処理中…」を消さない)
    @State private var commitGeneration = 0
    /// 開いたときの restoreCount。閉じるときに変わっていたら、戻した状態を下書きで上書きしない
    @State private var restoreCountAtOpen = 0

    private func db(_ value: Double) -> String {
        if abs(value) < 0.05 { return String(localized: "そのまま") }
        let amount = String(format: "%.1f", abs(value))
        return value > 0 ? String(localized: "強め +\(amount)") : String(localized: "弱め -\(amount)")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // 雑音を消す・音をととのえる(無料)
            if part == .all { EditorSectionTitle(title: String(localized: "音をきれいに")) }
            SoundCleanSection(draft: $draft, choose: chooseKind)

            // 声の変化・低音/中音/高音・ピッチは Standard の機能(音声効果)。無料プランでは、王冠を付けてプランの画面へ
            if part == .clean {
                EmptyView()
            } else if PlanStore.shared.allows(.audioEffects) {
                VStack(alignment: .leading, spacing: 6) {
                    EditorSectionTitle(title: String(localized: "声の変化"))
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(VoicePreset.allCases) { preset in
                                EditorChip(title: preset.displayName, isSelected: draft.voicePreset == preset) {
                                    draft.voicePreset = preset
                                }
                            }
                        }
                    }
                }

                EditorSliderRow(title: String(localized: "低音"), value: $draft.eqLow, range: -12...12, display: db(draft.eqLow))
                EditorSliderRow(title: String(localized: "中音"), value: $draft.eqMid, range: -12...12, display: db(draft.eqMid))
                EditorSliderRow(title: String(localized: "高音"), value: $draft.eqHigh, range: -12...12, display: db(draft.eqHigh))
                EditorSliderRow(title: String(localized: "ピッチ"),
                                value: $draft.pitchSemitones,
                                range: -12...12,
                                display: String(format: "%+.1f", draft.pitchSemitones))
            } else {
                Button {
                    PlanPaywall.present(for: .audioEffects)
                } label: {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "crown.fill")
                            .foregroundStyle(VM.Palette.accentInk)
                        Text("声の変化・低音/中音/高音・ピッチは Standard で使えます")
                            .font(.caption)
                            .foregroundStyle(VM.Palette.textSecondary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                }
                .buttonStyle(.plain)
            }

            HStack {
                if isProcessing {
                    ProgressView()
                        .controlSize(.small)
                        .tint(VM.Palette.control)
                    Text("処理中… 終わるとプレビューに反映されます")
                        .font(.caption)
                        .foregroundStyle(VM.Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if let errorText {
                    Text(errorText)
                        .font(.caption)
                        .foregroundStyle(VM.Palette.danger)
                        .fixedSize(horizontal: false, vertical: true)
                } else if hadNoNoise {
                    Text("消せる雑音はありませんでした")
                        .font(.caption)
                        .foregroundStyle(VM.Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                // 「音をきれいに」だけのときは、「なし」で戻せる
                if part == .all {
                    EditorChip(title: String(localized: "リセット"), isSelected: false) {
                        draft = AudioEffects()
                    }
                    .disabled(draft.isIdentity)
                    .opacity(draft.isIdentity ? 0.4 : 1)
                }
            }
        }
        .padding(.top, 6)
        .onAppear {
            if !didLoad {
                didLoad = true
                draft = effects
                hadNoNoise = AudioEffectsRenderer.hadNoNoise(url, effects: effects)
                restoreCountAtOpen = project?.restoreCount ?? 0
            }
        }
        .onChange(of: draft) { _, newValue in
            schedule(newValue)
        }
        .onDisappear {
            debounceTask?.cancel()
            debounceTask = nil
            // ✕ / 元に戻す / やり直す で開いたときの状態に戻されていたら、下書きで上書きしない
            if let project, project.restoreCount != restoreCountAtOpen { return }
            // 閉じたときに未反映の変更があれば、待たずに反映する
            let pending = draft
            if pending != effects {
                let report = onBackgroundError
                Task { @MainActor in
                    let ok = await commit(pending)
                    // 閉じたあとに失敗したら、パネルの中の赤い文は見えないので、呼び出し側に知らせる
                    if !ok {
                        report?(String(localized: "音声効果を反映できませんでした。もう一度お試しください"))
                    }
                }
            }
        }
    }

    /// 使っている範囲の音を聞き分けて、残す音を選ぶ
    private func chooseKind() async -> SoundCleanup.Kind? {
        if let clip = project?.clips.first(where: { $0.id == itemID }) {
            return await SoundKindFinder.find(url: clip.url, ranges: [(clip.startTime, clip.endTime)])
        }
        if let sound = project?.narration.first(where: { $0.id == itemID }) {
            return await SoundKindFinder.find(url: sound.url, ranges: [(sound.sourceStart, sound.sourceEnd)])
        }
        return nil
    }

    private func schedule(_ newValue: AudioEffects) {
        debounceTask?.cancel()
        debounceTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 600_000_000)
            if Task.isCancelled { return }
            await commit(newValue)
        }
    }

    /// 戻り値: 失敗したときだけ false(同じ値・取り消し・書かずに終わったときは true)
    @MainActor
    @discardableResult
    private func commit(_ newValue: AudioEffects) async -> Bool {
        if newValue == effects { return true }
        hadNoNoise = false
        if newValue.isIdentity {
            effects = newValue
            return true
        }
        isProcessing = true
        errorText = nil
        // 「処理中…」を消すのは最後に頼んだ処理だけ(前は古い処理が終わった時点で消え、終わったと勘違いしやすかった)
        commitGeneration += 1
        let generation = commitGeneration
        defer {
            if generation == commitGeneration { isProcessing = false }
        }
        do {
            // 前の値の処理は止める(AudioEffectsRenderer)
            guard let project else { return true }
            let plan = FXPlan(project.snapshot(), changing: itemID, to: newValue)
            let r = await plan.resolve(.init(url: url, fx: newValue))
            try Task.checkCancellation()
            let quiet = try await FXPlan.$span.withValue(r) {
                _ = try await AudioEffectsRenderer.processedURL(for: url, effects: newValue, supersedesPrevious: true)
                return AudioEffectsRenderer.hadNoNoise(url, effects: newValue)
            }
            // 待っている間に ✕ で閉じられた / 次の変更が入ったら、この結果は書かない
            guard !Task.isCancelled else { return true }
            hadNoNoise = quiet
            effects = newValue
            return true
        } catch is CancellationError {
            // 何もしない
            return true
        } catch {
            errorText = String(localized: "音声効果を反映できませんでした。もう一度お試しください(\(error.localizedDescription))")
            return false
        }
    }
}

// MARK: - ビート検出

struct EditorBeatDetectPanel: View {
    let project: EditorProject
    let history: EditorHistory
    let clipID: UUID

    @State private var sensitivity: Double = 0.5
    @State private var isRunning = false
    /// 検出したビート(元素材上の秒)
    @State private var beats: [Double] = []
    @State private var bpm: Double?
    @State private var message: String?
    @State private var errorText: String?
    @State private var task: Task<Void, Never>?
    /// BGM の拍を使う(BGM があるときの既定)。オフならこのクリップの音を解析する
    @State private var useBGM = true

    private var clip: Clip? { project.clips.first(where: { $0.id == clipID }) }

    /// BGM の拍を使うか(BGM が無ければクリップの音)
    private var usesBGM: Bool { useBGM && project.audio.bgmURL != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {

            // 解析する音: BGM の拍か、このクリップの音(前はクリップの音だけで、話している動画では話し声で分割されていた)
            if project.audio.bgmURL != nil {
                HStack(spacing: 8) {
                    EditorChip(title: String(localized: "BGM の拍"), isSelected: usesBGM) {
                        useBGM = true
                    }
                    EditorChip(title: String(localized: "クリップの音"), isSelected: !usesBGM) {
                        useBGM = false
                    }
                    Spacer()
                }
                .disabled(isRunning)
            }

            EditorSliderRow(title: String(localized: "感度"),
                            value: $sensitivity,
                            range: 0.1...1.0,
                            display: clipFXPercent(sensitivity))
                .disabled(isRunning)
            HStack {
                Spacer()
                EditorChip(title: String(localized: "リセット"), isSelected: false) {
                    sensitivity = 0.5
                }
                .disabled(isRunning)
            }

            HStack(spacing: 10) {
                EditorPillButton(title: isRunning ? String(localized: "探しています…") : String(localized: "ビートを探す"), systemImage: "metronome", prominent: true) {
                    detect()
                }
                .disabled(isRunning || clip == nil || !(usesBGM || (clip?.hasAudio ?? false)))
                .opacity(isRunning ? 0.6 : 1)

                if isRunning {
                    ProgressView()
                        .controlSize(.small)
                        .tint(VM.Palette.control)
                    Button {
                        task?.cancel()
                    } label: {
                        Text("キャンセル")
                            .font(.footnote)
                            .foregroundStyle(VM.Palette.textSecondary)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }

            // BGM が流れている範囲ぜんぶの拍にマーカーを付ける(クリップごとに探さなくてよい。
            // BGM の拍は曲に付いたマーカーなので、あとで映像を詰めても曲からずれない)
            if project.audio.bgmURL != nil {
                HStack(spacing: 10) {
                    EditorPillButton(title: String(localized: "BGM 全体のビートを調べる"), systemImage: "music.note") {
                        detectWholeBGM()
                    }
                    .disabled(isRunning)
                    .opacity(isRunning ? 0.6 : 1)
                    Spacer()
                }
            }

            if let clip, !clip.hasAudio, !usesBGM {
                Text("このクリップには音声がありません")
                    .font(.caption)
                    .foregroundStyle(VM.Palette.textSecondary)
            }

            if let errorText {
                Text(errorText)
                    .font(.caption)
                    .foregroundStyle(VM.Palette.danger)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let message {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(VM.Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !beats.isEmpty {
                HStack(spacing: 10) {
                    EditorPillButton(title: String(localized: "ビートの位置で分割"), systemImage: "square.split.2x1") {
                        splitAtBeats()
                    }
                    EditorPillButton(title: String(localized: "ビートのマーカーを消す"), systemImage: "flag.slash") {
                        removeBeatMarkers()
                    }
                    Spacer()
                }
            }
        }
        .padding(.top, 6)
        .onAppear {
            restoreBeatsFromMarkers()
        }
        .onDisappear {
            task?.cancel()
        }
    }

    /// 前に付けたビートマーカーから、分割に使うビート(元素材上の秒)を組み立て直す
    /// (閉じて開き直しても「ビートの位置で分割」「ビートのマーカーを消す」が使えるように)
    private func restoreBeatsFromMarkers() {
        guard beats.isEmpty, let clip, let range = ClipFXTimeline.range(of: clipID, in: project) else { return }
        let found = project.markers
            .filter { $0.kind == .beat && $0.time >= range.lowerBound - 0.01 && $0.time <= range.upperBound + 0.01 }
            .map { ClipFXTimeline.shownSourceTime(outputOffset: $0.time - range.lowerBound, clip: clip) }
        guard !found.isEmpty else { return }
        beats = found.sorted()
        bpm = BeatDetector.estimateBPM(onsets: beats)
    }

    private func detect() {
        guard let clip else { return }
        task?.cancel()
        isRunning = true
        errorText = nil
        message = nil
        let url = clip.url
        let start = clip.startTime
        let end = clip.endTime
        let sens = sensitivity
        let bgmURL = usesBGM ? project.audio.bgmURL : nil
        let bgmOffset = project.audio.bgmSourceStart
        // BGM を一部だけに流しているときは、その範囲の中の拍だけ(曲は範囲の頭から鳴る)
        let bgmSpan = project.audio.bgmRange(total: TimelineView.timelineDuration(for: project.snapshot()))
        let clipRange = ClipFXTimeline.range(of: clipID, in: project)
        // BGM の拍から付けるマーカーは、曲に付いたマーカーにする(映像を詰めても動かさない)
        let beatsFromBGM: Bool = bgmURL != nil && clipRange != nil
        task = Task { @MainActor in
            do {
                let found: [Double]
                let tempoSource: [Double]
                if let bgmURL, let clipRange {
                    // BGM の拍(出力タイムライン上の秒)のうち、このクリップに重なるものを、画面に出ている元の動画の秒にする
                    let fromSong = try await BeatDetector.detectBGMBeats(url: bgmURL,
                                                                         covering: max(1, clipRange.upperBound + 1 - bgmSpan.start),
                                                                         sourceStart: bgmOffset, sensitivity: sens)
                    let timeline = fromSong.map { $0 + bgmSpan.start }.filter { $0 <= bgmSpan.end + 0.001 }
                    let inClip = timeline.filter { $0 >= clipRange.lowerBound && $0 <= clipRange.upperBound }
                    found = inClip.map { ClipFXTimeline.shownSourceTime(outputOffset: $0 - clipRange.lowerBound, clip: clip) }
                    tempoSource = timeline
                } else {
                    found = try await BeatDetector.detectBeats(url: url, start: start, end: end, sensitivity: sens)
                    tempoSource = found
                }
                if Task.isCancelled {
                    isRunning = false
                    return
                }
                beats = found.sorted()
                bpm = BeatDetector.estimateBPM(onsets: tempoSource)
                addMarkers(sourceBeats: beats, fromBGM: beatsFromBGM)
                var text = String(localized: "\(beats.count) 個のビートを見つけてマーカーを付けました。")
                if let bpm, bpm.isFinite, bpm > 0 {
                    text += String(localized: "(テンポ: 1分間に約 \(Int(bpm.rounded())) 拍)")
                }
                message = text
            } catch is CancellationError {
                message = String(localized: "キャンセルしました。")
            } catch {
                if !Task.isCancelled {
                    errorText = String(localized: "ビートを見つけられませんでした。もう一度お試しください(\(error.localizedDescription))")
                }
            }
            isRunning = false
        }
    }

    /// BGM が流れている範囲ぜんぶの拍にマーカーを付ける(曲に付いたマーカー。前に付けた BGM の拍は入れ替える)
    private func detectWholeBGM() {
        guard let bgmURL = project.audio.bgmURL else { return }
        task?.cancel()
        isRunning = true
        errorText = nil
        message = nil
        let sens = sensitivity
        let bgmOffset = project.audio.bgmSourceStart
        let bgmSpan = project.audio.bgmRange(total: TimelineView.timelineDuration(for: project.snapshot()))
        let length: Double = bgmSpan.end - bgmSpan.start
        task = Task { @MainActor in
            do {
                var times: [Double] = []
                if length > 0.2 {
                    // 曲の中の秒(流し始めからの秒)→ 出力タイムラインの秒
                    let fromSong = try await BeatDetector.detectBGMBeats(url: bgmURL, covering: max(1, length),
                                                                         sourceStart: bgmOffset, sensitivity: sens)
                    times = fromSong.map { $0 + bgmSpan.start }.filter { $0 <= bgmSpan.end + 0.001 }
                }
                if Task.isCancelled {
                    isRunning = false
                    return
                }
                if times.isEmpty {
                    message = String(localized: "BGM のビートが見つかりませんでした。")
                    isRunning = false
                    return
                }
                history.record(project)
                project.markers.removeAll { marker in
                    guard marker.kind == .beat else { return false }
                    if marker.fromBGM { return true }
                    // 前の版で BGM から付けた拍(曲に付いた印が無い)は、同じ位置に新しい拍が来るものだけ消す
                    return times.contains { abs($0 - marker.time) < 0.02 }
                }
                for t in times {
                    var marker = TimelineMarker(time: t, name: "", kind: .beat)
                    marker.fromBGM = true
                    project.markers.append(marker)
                }
                project.sortMarkers()
                // このクリップに重なる拍を「ビートの位置で分割」で使えるようにする
                beats = []
                restoreBeatsFromMarkers()
                let tempo: Double? = BeatDetector.estimateBPM(onsets: times)
                bpm = tempo
                var text = String(localized: "BGM 全体で \(times.count) 個のビートにマーカーを付けました。")
                if let tempo, tempo.isFinite, tempo > 0 {
                    text += String(localized: "(テンポ: 1分間に約 \(Int(tempo.rounded())) 拍)")
                }
                message = text
            } catch is CancellationError {
                message = String(localized: "キャンセルしました。")
            } catch {
                if !Task.isCancelled {
                    errorText = String(localized: "ビートを見つけられませんでした。もう一度お試しください(\(error.localizedDescription))")
                }
            }
            isRunning = false
        }
    }

    /// このクリップの範囲にある古いビートマーカーを消して、新しいビートを追加する。
    /// fromBGM: BGM の拍から付けた(曲に付いたマーカーにする。映像を詰めても動かさない)
    private func addMarkers(sourceBeats: [Double], fromBGM: Bool) {
        guard let clip, let range = ClipFXTimeline.range(of: clipID, in: project) else { return }
        history.record(project)
        project.markers.removeAll {
            $0.kind == .beat && $0.time >= range.lowerBound - 0.01 && $0.time <= range.upperBound + 0.01
        }
        for beat in sourceBeats {
            // 逆再生のクリップでは、元の動画の秒を鏡に映した位置で鳴る
            let t = range.lowerBound + ClipFXTimeline.outputOffset(shownSourceTime: beat, clip: clip)
            if t <= range.upperBound + 0.01 {
                var marker = TimelineMarker(time: t, name: "", kind: .beat)
                marker.fromBGM = fromBGM
                project.markers.append(marker)
            }
        }
        project.sortMarkers()
    }

    private func removeBeatMarkers() {
        guard let range = ClipFXTimeline.range(of: clipID, in: project) else { return }
        history.record(project)
        project.markers.removeAll {
            $0.kind == .beat && $0.time >= range.lowerBound - 0.01 && $0.time <= range.upperBound + 0.01
        }
        message = String(localized: "ビートのマーカーを消しました。")
    }

    /// ビート(元素材上の秒)ごとにクリップを分割する。0.25 秒より近いビートは飛ばす
    private func splitAtBeats() {
        guard !beats.isEmpty else { return }
        history.record(project)
        var currentID = clipID
        var lastSplit = -Double.infinity
        var count = 0
        for beat in beats.sorted() {
            if beat - lastSplit < 0.25 { continue }
            guard let idx = project.index(of: currentID) else { break }
            let piece = project.clips[idx]
            guard beat > piece.startTime + 0.2, beat < piece.endTime - 0.2 else { continue }
            if project.splitClip(id: currentID, atSourceTime: beat) {
                count += 1
                lastSplit = beat
                if let newIdx = project.index(of: currentID), newIdx + 1 < project.clips.count {
                    currentID = project.clips[newIdx + 1].id
                }
            }
        }
        message = count > 0 ? String(localized: "\(count) か所で分割しました") : String(localized: "分割できる位置がありませんでした")
    }
}

// MARK: - HSL

struct EditorHSLPanel: View {
    @Binding var clip: Clip

    @State private var band: Int = 0

    private var bandBinding: Binding<HSLBand> {
        Binding<HSLBand>(
            get: {
                let bands = clip.filter.hsl.bands
                return bands.indices.contains(band) ? bands[band] : HSLBand()
            },
            set: { newValue in
                var hsl = clip.filter.hsl
                if hsl.bands.count < 8 {
                    hsl.bands = Array(repeating: HSLBand(), count: 8)
                }
                if hsl.bands.indices.contains(band) {
                    hsl.bands[band] = newValue
                }
                clip.filter.hsl = hsl
            }
        )
    }

    /// 帯の丸の色(帯の中心の色相。FilterLUT.hslBandCenters)
    private func bandColor(_ index: Int) -> Color {
        Color(hue: FilterLUT.hslBandCenter(index, count: 8) / 360.0, saturation: 0.85, brightness: 0.95)
    }

    private func isBandIdentity(_ index: Int) -> Bool {
        let bands = clip.filter.hsl.bands
        return bands.indices.contains(index) ? bands[index].isIdentity : true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                EditorSectionTitle(title: String(localized: "調整する色"))
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(0..<8, id: \.self) { index in
                            let name = HSLAdjustment.bandNames.indices.contains(index) ? HSLAdjustment.bandNames[index] : "\(index)"
                            Button {
                                EditorHaptics.tap()
                                band = index
                            } label: {
                                VStack(spacing: 4) {
                                    Circle()
                                        .fill(bandColor(index))
                                        .frame(width: 26, height: 26)
                                        .overlay(
                                            Circle()
                                                .stroke(band == index ? VM.Palette.ink : Color.clear, lineWidth: 3)
                                                .padding(-3)
                                        )
                                        .overlay(alignment: .topTrailing) {
                                            if !isBandIdentity(index) {
                                                Circle()
                                                    .fill(VM.Palette.ink)
                                                    .frame(width: 7, height: 7)
                                                    .offset(x: 2, y: -2)
                                            }
                                        }
                                    Text(name)
                                        .font(.caption2)
                                        .foregroundStyle(band == index ? VM.Palette.ink : VM.Palette.textSecondary)
                                }
                                .frame(width: 44)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            EditorSliderRow(title: String(localized: "色相"),
                            value: bandBinding.hue,
                            range: -1...1,
                            display: FilterPickerView.signed(bandBinding.wrappedValue.hue * 100))
            EditorSliderRow(title: String(localized: "彩度"),
                            value: bandBinding.saturation,
                            range: -1...1,
                            display: FilterPickerView.signed(bandBinding.wrappedValue.saturation * 100))
            EditorSliderRow(title: String(localized: "明るさ(色の調整)", defaultValue: "明るさ"),
                            value: bandBinding.luminance,
                            range: -1...1,
                            display: FilterPickerView.signed(bandBinding.wrappedValue.luminance * 100))

            HStack(spacing: 8) {
                EditorChip(title: String(localized: "この色をリセット"), isSelected: false) {
                    bandBinding.wrappedValue = HSLBand()
                }
                .disabled(isBandIdentity(band))
                .opacity(isBandIdentity(band) ? 0.4 : 1)
                Spacer()
                EditorChip(title: String(localized: "すべてリセット"), isSelected: false) {
                    clip.filter.hsl = HSLAdjustment()
                }
                .disabled(clip.filter.hsl.isIdentity)
                .opacity(clip.filter.hsl.isIdentity ? 0.4 : 1)
            }
        }
        .padding(.top, 6)
    }
}

// MARK: - LUT

struct EditorLUTPanel: View {
    @Binding var clip: Clip

    @State private var names: [String] = []
    @State private var importToken: UUID?
    @State private var showImporter = false
    @State private var errorText: String?

    private var cubeTypes: [UTType] {
        var types: [UTType] = []
        if let cube = UTType(filenameExtension: "cube") { types.append(cube) }
        types.append(.plainText)
        types.append(.data)
        return types
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {

            VStack(alignment: .leading, spacing: 6) {
                EditorSectionTitle(title: "LUT")
                if names.isEmpty {
                    lutIntro
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        EditorChip(title: String(localized: "なし"), isSelected: clip.filter.lutFileName == nil) {
                            clip.filter.lutFileName = nil
                        }
                        ForEach(names, id: \.self) { name in
                            EditorChip(title: displayName(name), isSelected: clip.filter.lutFileName == name) {
                                importToken = nil
                                clip.filter.lutFileName = name
                                if clip.filter.lutIntensity <= 0 { clip.filter.lutIntensity = 1 }
                                errorText = nil
                                FilterLUT.warm([name], refresh: true)
                            }
                        }
                    }
                }
            }

            EditorSliderRow(title: String(localized: "強さ"),
                            value: $clip.filter.lutIntensity,
                            range: 0...1,
                            display: clipFXPercent(clip.filter.lutIntensity))
                .disabled(clip.filter.lutFileName == nil)
                .opacity(clip.filter.lutFileName == nil ? 0.4 : 1)

            HStack {
                EditorPillButton(title: String(localized: ".cube を読み込む"), systemImage: "square.and.arrow.down") {
                    showImporter = true
                }
                // 読み込み中はパネル全体が押せなくなるので、その理由を見せる
                if importToken != nil {
                    ProgressView()
                        .controlSize(.small)
                        .tint(VM.Palette.control)
                    Text("読み込んでいます…")
                        .font(.caption)
                        .foregroundStyle(VM.Palette.textSecondary)
                }
                Spacer()
                EditorChip(title: String(localized: "リセット"), isSelected: false) {
                    clip.filter.lutFileName = nil
                    clip.filter.lutIntensity = 1
                }
                .disabled(clip.filter.lutFileName == nil)
                .opacity(clip.filter.lutFileName == nil ? 0.4 : 1)
            }

            if let errorText {
                Text(errorText)
                    .font(.caption)
                    .foregroundStyle(VM.Palette.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, 6)
        .disabled(importToken != nil)
        .onDisappear { importToken = nil }
        .onAppear {
            names = MediaTools.storedLUTNames()
        }
        .fileImporter(isPresented: $showImporter,
                      allowedContentTypes: cubeTypes,
                      allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                let token = UUID()
                importToken = token
                let id = clip.id
                Task { @MainActor in
                    defer { if importToken == token { importToken = nil } }
                    do {
                        let name = try await FilterLUT.importFile(url)
                        guard importToken == token, clip.id == id else { return }
                        names = MediaTools.storedLUTNames()
                        clip.filter.lutFileName = name
                        if clip.filter.lutIntensity <= 0 { clip.filter.lutIntensity = 1 }
                        errorText = nil
                    } catch {
                        guard importToken == token else { return }
                        errorText = String(localized: "LUT を読み込めませんでした: \(error.localizedDescription)")
                    }
                }
            case .failure(let error):
                errorText = String(localized: "LUT を読み込めませんでした: \(error.localizedDescription)")
            }
        }
    }

    /// まだ 1 つも読み込んでいないときの説明(LUT が何かを知らない人のため)
    private var lutIntro: some View {
        ClipFXHint(text: String(localized: "LUT は色味をまとめて変えるファイル(.cube)です。持っている場合は読み込んで使えます。なくても「カラープリセット」で色を変えられます。"))
    }

    private func displayName(_ fileName: String) -> String {
        let base = (fileName as NSString).deletingPathExtension
        return base.isEmpty ? fileName : base
    }
}

// MARK: - 色合わせ

struct EditorColorMatchPanel: View {
    let project: EditorProject
    @Binding var clip: Clip

    @State private var selectedReference: UUID?
    @State private var isWorking = false
    @State private var errorText: String?
    /// 直前のカラーマッチで、お手本とほとんど同じ色だった(ほぼ何も変えなかった)
    @State private var nearlySame = false

    private var candidates: [Clip] {
        project.clips.filter { $0.id != clip.id }
    }

    /// カラーマッチが書く 4 つ(明るさ・コントラスト・彩度・色温度)のどれかが変わっているか
    private var hasMatch: Bool {
        let a = clip.filter.adjustments
        return a.brightness != 0 || a.contrast != 1 || a.saturation != 1 || a.temperature != 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("お手本のクリップをタップすると色を近づけます")
                .font(.caption)
                .foregroundStyle(VM.Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            if candidates.isEmpty {
                Text("ほかのクリップがありません")
                    .font(.caption)
                    .foregroundStyle(VM.Palette.textSecondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(candidates) { candidate in
                            Button {
                                EditorHaptics.tap()
                                match(to: candidate)
                            } label: {
                                VStack(spacing: 4) {
                                    ZStack {
                                        Color.black
                                        if let image = candidate.thumbnail {
                                            Image(uiImage: image)
                                                .resizable()
                                                .scaledToFill()
                                        } else {
                                            Image(systemName: "film")
                                                .foregroundStyle(VM.Palette.textSecondary)
                                        }
                                    }
                                    .frame(width: 72, height: 72)
                                    .clipShape(RoundedRectangle(cornerRadius: BrandStyle.Radius.chip))
                                    .brandSelected(selectedReference == candidate.id, cornerRadius: BrandStyle.Radius.chip)
                                    Text(candidate.name)
                                        .font(.caption2)
                                        .lineLimit(1)
                                        .foregroundStyle(selectedReference == candidate.id ? VM.Palette.ink : VM.Palette.ink.opacity(0.7))
                                }
                                .frame(width: 78)
                                // はみ出した横長のサムネイルで、隣の候補のタップを横取りしない
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(isWorking)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            HStack {
                if isWorking {
                    ProgressView()
                        .controlSize(.small)
                        .tint(VM.Palette.control)
                    Text("色を合わせています…")
                        .font(.caption)
                        .foregroundStyle(VM.Palette.textSecondary)
                } else if let errorText {
                    Text(errorText)
                        .font(.caption)
                        .foregroundStyle(VM.Palette.danger)
                } else if selectedReference != nil {
                    Text(nearlySame ? String(localized: "すでに近い色です") : String(localized: "カラー補正に反映しました"))
                        .font(.caption)
                        .foregroundStyle(VM.Palette.textSecondary)
                }
                Spacer()
                // カラーマッチが書いた 4 つだけ戻す(露出・ハイライトなど、ほかの「カラー補正」はそのまま)
                EditorChip(title: String(localized: "リセット"), isSelected: false) {
                    clip.filter.adjustments.brightness = 0
                    clip.filter.adjustments.contrast = 1
                    clip.filter.adjustments.saturation = 1
                    clip.filter.adjustments.temperature = 0
                    selectedReference = nil
                }
                .disabled(!hasMatch)
                .opacity(hasMatch ? 1 : 0.4)
            }
        }
        .padding(.top, 6)
    }

    private func match(to reference: Clip) {
        isWorking = true
        errorText = nil
        nearlySame = false
        let source = clip
        // ✕ / 元に戻す で開いたときの状態に戻されたら(restoreCount が変わる)、戻したクリップに結果を書かない
        let restoreCountAtStart = project.restoreCount
        Task { @MainActor in
            // どちらも今のトリミング範囲の中ほどのコマで比べる。お手本は付けた色(プリセット・LUT・補正・HSL)を掛けた見えている色、
            // こちらは書き換える 4 つ(明るさ・コントラスト・彩度・色温度)を初期値にした色。
            // 前は読み込んだときの元素材 0.1 秒・色補正前のコマ(Clip.thumbnail)どうしで比べていた
            let referenceImage = await ClipColorSample.image(for: reference, settings: reference.filter)
            let sourceImage = await ClipColorSample.image(for: source,
                                                          settings: ClipColorSample.withoutMatchedAdjustments(source.filter))
            guard project.restoreCount == restoreCountAtStart else {
                isWorking = false
                return
            }
            guard let referenceImage, let sourceImage else {
                errorText = String(localized: "映像の色を読み取れませんでした。もう一度お試しください。")
                isWorking = false
                return
            }
            let suggested = FilterEngine.suggestedAdjustments(toMatch: referenceImage, from: sourceImage)
            nearlySame = abs(suggested.brightness) < 0.02 && abs(suggested.contrast - 1) < 0.02
                && abs(suggested.saturation - 1) < 0.02 && abs(suggested.temperature) < 0.02
            // 明るさ・コントラスト・彩度・色温度だけ書く(露出・ハイライト・シャープなど、ほかの「カラー補正」はそのまま)
            var adjustments = clip.filter.adjustments
            adjustments.brightness = suggested.brightness
            adjustments.contrast = suggested.contrast
            adjustments.saturation = suggested.saturation
            adjustments.temperature = suggested.temperature
            clip.filter.adjustments = adjustments
            selectedReference = reference.id
            isWorking = false
        }
    }
}

/// カラーマッチ・自動補正で色を測るコマ。クリップの今のトリミング範囲の中ほどから取り直す
/// (Clip.thumbnail は読み込んだときの元素材 0.1 秒のコマのままで、分割・無音カット・トリミングでは変わらない)。
/// settings を渡すと、その色の設定を掛けた絵にする(見えている色で比べるため)
enum ClipColorSample {
    static func image(for clip: Clip, settings: FilterSettings? = nil) async -> UIImage? {
        var image: UIImage? = nil
        if let still = clip.stillImageURL {
            image = MediaStore.makeImageClipThumbnail(url: still, maxPixel: 320)
        } else {
            image = await MediaStore.thumbnail(for: clip.url, at: (clip.startTime + clip.endTime) / 2, maxPixel: 320)
        }
        guard let base = image ?? clip.thumbnail else { return nil }
        guard let settings, !settings.isIdentity else { return base }
        return FilterEngine.preview(base, settings: settings) ?? base
    }

    /// カラーマッチが書く 4 つ(明るさ・コントラスト・彩度・色温度)を初期値にした設定
    static func withoutMatchedAdjustments(_ settings: FilterSettings) -> FilterSettings {
        var result = settings
        result.adjustments.brightness = 0
        result.adjustments.contrast = 1
        result.adjustments.saturation = 1
        result.adjustments.temperature = 0
        return result
    }
}

// MARK: - スコープ(ヒストグラム・波形)

struct ScopeSheetView: View {
    let player: PlayerController
    let clip: Clip?

    @Environment(\.dismiss) private var dismiss

    @State private var frameImage: UIImage?
    @State private var histogram: [Float] = []
    @State private var waveform: [[Float]] = []
    @State private var meanR: Float = 0
    @State private var meanG: Float = 0
    @State private var meanB: Float = 0
    @State private var isLoading = false
    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    frameSection
                    histogramSection
                    waveformSection
                    meansSection
                    if let errorText {
                        Text(errorText)
                            .font(.footnote)
                            .foregroundStyle(VM.Palette.danger)
                    }
                }
                .padding()
            }
            .background(VM.Palette.base)
            .navigationTitle("カラースコープ")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        Task { await capture() }
                    } label: {
                        Label("更新", systemImage: "arrow.clockwise")
                    }
                    .disabled(isLoading)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("閉じる") { dismiss() }
                }
            }
            .task {
                await capture()
            }
        }
        .vmScheme()
    }

    // MARK: 表示

    private var frameSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("再生位置 \(MediaTimeText.precise(player.currentTime)) の画面")
                    .font(.caption)
                    .foregroundStyle(VM.Palette.textSecondary)
                Spacer()
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .tint(VM.Palette.control)
                }
            }
            ZStack {
                VM.Palette.wash.opacity(0.06)
                if let frameImage {
                    Image(uiImage: frameImage)
                        .resizable()
                        .scaledToFit()
                } else {
                    Image(systemName: "photo")
                        .foregroundStyle(VM.Palette.textSecondary)
                }
            }
            .frame(height: 160)
            .clipShape(RoundedRectangle(cornerRadius: VM.Radius.adjusted(10)))
        }
    }

    private var histogramSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("ヒストグラム")
                .font(.caption)
                .foregroundStyle(VM.Palette.textSecondary)
            Canvas { context, size in
                let values = histogram
                guard !values.isEmpty else { return }
                let maxValue = max(values.max() ?? 1, 0.0001)
                let barWidth = size.width / CGFloat(values.count)
                for (i, v) in values.enumerated() {
                    let h = CGFloat(v / maxValue) * (size.height - 4)
                    let rect = CGRect(x: CGFloat(i) * barWidth, y: size.height - h, width: max(barWidth - 1, 1), height: h)
                    context.fill(Path(rect), with: .color(VM.Palette.ink.opacity(0.85)))
                }
            }
            .frame(height: 120)
            .background(VM.Palette.wash.opacity(0.06), in: RoundedRectangle(cornerRadius: VM.Radius.adjusted(10)))
            // 軸の目盛り: 左が暗い、右が明るい
            HStack {
                Image(systemName: "moon.fill")
                Spacer()
                Image(systemName: "sun.max.fill")
            }
            .font(.system(size: 9))
            .foregroundStyle(VM.Palette.textSecondary)
            .accessibilityHidden(true)
        }
    }

    private var waveformSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("波形")
                .font(.caption)
                .foregroundStyle(VM.Palette.textSecondary)
            Canvas { context, size in
                let columns = waveform
                guard !columns.isEmpty else { return }
                var maxValue: Float = 0.0001
                for column in columns {
                    for v in column where v > maxValue { maxValue = v }
                }
                let cellW = size.width / CGFloat(columns.count)
                for (ci, column) in columns.enumerated() {
                    guard !column.isEmpty else { continue }
                    let cellH = size.height / CGFloat(column.count)
                    for (ri, v) in column.enumerated() {
                        let alpha = Double(min(max(v / maxValue, 0), 1))
                        guard alpha > 0.01 else { continue }
                        // row 0 = 暗い(下)、最後 = 明るい(上)
                        let rect = CGRect(x: CGFloat(ci) * cellW,
                                          y: size.height - CGFloat(ri + 1) * cellH,
                                          width: ceil(cellW),
                                          height: ceil(cellH))
                        context.fill(Path(rect), with: .color(Color.green.opacity(0.15 + alpha * 0.85)))
                    }
                }
            }
            .frame(height: 140)
            .background(VM.Palette.wash.opacity(0.06), in: RoundedRectangle(cornerRadius: VM.Radius.adjusted(10)))
            // 軸の目盛り: 上が明るい、下が暗い
            .overlay(alignment: .leading) {
                VStack {
                    Image(systemName: "sun.max.fill")
                    Spacer()
                    Image(systemName: "moon.fill")
                }
                .font(.system(size: 9))
                .foregroundStyle(VM.Palette.textSecondary)
                .padding(4)
                .accessibilityHidden(true)
            }
        }
    }

    private var meansSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("RGB 平均")
                .font(.caption)
                .foregroundStyle(VM.Palette.textSecondary)
            HStack(spacing: 16) {
                meanLabel(String(localized: "赤"), meanR, .red)
                meanLabel(String(localized: "緑"), meanG, .green)
                meanLabel(String(localized: "青"), meanB, .blue)
                Spacer()
            }
        }
    }

    private func meanLabel(_ name: String, _ value: Float, _ color: Color) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 10, height: 10)
            Text("\(name) \(Int((min(max(Double(value), 0), 1) * 100).rounded()))%")
                .font(.callout)
                .monospacedDigit()
        }
    }

    // MARK: 取得

    @MainActor
    private func capture() async {
        isLoading = true
        errorText = nil
        var cgImage: CGImage? = nil

        // いまのプレビュー(合成後)のコマ
        if let item = player.player.currentItem {
            let generator = AVAssetImageGenerator(asset: item.asset)
            generator.videoComposition = item.videoComposition
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 480, height: 480)
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            let time = CMTime(seconds: max(0, player.currentTime), preferredTimescale: 600)
            if let result = try? await generator.image(at: time) {
                cgImage = result.image
            }
        }

        // 取れなければクリップのサムネイル
        if cgImage == nil, let clip {
            if let still = clip.stillImageURL {
                cgImage = MediaStore.makeImageClipThumbnail(url: still, maxPixel: 480)?.cgImage
            } else {
                let location = clip.startTime
                cgImage = await MediaStore.thumbnail(for: clip.url, at: location, maxPixel: 480)?.cgImage
            }
        }

        guard let cgImage else {
            errorText = String(localized: "画面を読み取れませんでした。再生位置を動かしてもう一度お試しください。")
            isLoading = false
            return
        }

        frameImage = UIImage(cgImage: cgImage)
        histogram = ScopeAnalyzer.luminanceHistogram(cgImage, bins: 64)
        waveform = ScopeAnalyzer.waveform(cgImage, columns: 64, rows: 32)
        let means = ScopeAnalyzer.rgbMeans(cgImage)
        meanR = means.r
        meanG = means.g
        meanB = means.b
        isLoading = false
    }
}

// MARK: - オーバーレイのビデオトランジション

/// 重ねた素材(オーバーレイ)が出てくるとき・消えるときのトランジション。
/// 上の「イン / アウト」で切り替え、種類と長さは 1 組だけ見せる
struct EditorOverlayTransitionPanel: View {
    @Binding var overlay: OverlayClip
    /// 選んでいる間、出てくるところ(消えるところ)をプレビューで繰り返すために使う(無ければ繰り返さない)
    var player: PlayerController? = nil

    @State private var side: EditorInOutSide = .enter

    /// オーバーレイの長さの半分まで(種類ごとの上限まで。最大 8 秒。描画の transitionState も長さの半分まで)
    private var maxDuration: Double {
        let typeLimit = (side == .enter ? overlay.transitionIn : overlay.transitionOut).type.maxDuration
        return max(0.25, min(typeLimit, overlay.duration / 2))
    }

    /// イン: 出てくる 0.5 秒前〜切り替わりの 1 秒後 / アウト: 切り替わりの 1 秒前〜消えた 0.5 秒後
    private var loopRange: ClosedRange<Double> {
        if side == .enter {
            let start = overlay.start
            return max(0, start - 0.5)...(start + min(overlay.transitionIn.duration, maxDuration) + 1)
        }
        let end = overlay.end
        return max(0, end - min(overlay.transitionOut.duration, maxDuration) - 1)...(end + 0.5)
    }

    /// いま選んでいる側(イン / アウト)のトランジション
    private var current: Binding<ClipTransition> {
        Binding(get: { side == .enter ? overlay.transitionIn : overlay.transitionOut },
                set: { newValue in
                    var value = newValue
                    // 上限の短い種類に変えたら、長さもその上限まで縮める
                    value.duration = min(value.duration, value.type.maxDuration)
                    if side == .enter {
                        overlay.transitionIn = value
                    } else {
                        overlay.transitionOut = value
                    }
                })
    }

    var body: some View {
        let transition = current
        let isNone = transition.wrappedValue.type == .none
        VStack(alignment: .leading, spacing: 14) {
            EditorInOutPicker(side: $side)

            TransitionTypePicker(selection: transition.type)

            HStack(alignment: .bottom, spacing: 12) {
                EditorSliderRow(title: String(localized: "長さ"),
                                value: transition.duration,
                                range: 0.2...maxDuration,
                                display: clipFXSeconds(min(transition.wrappedValue.duration, maxDuration)))
                    .disabled(isNone)
                    .opacity(isNone ? 0.4 : 1)
                // アウトはインと同じにすることが多いので、ひと押しでそろえる
                if side == .exit, overlay.transitionIn.isActive, overlay.transitionOut != overlay.transitionIn {
                    EditorChip(title: String(localized: "インと同じ"), isSelected: false) {
                        overlay.transitionOut = overlay.transitionIn
                    }
                }
            }
        }
        .padding(.top, 6)
        // 選んでいる間は、出てくるところ(消えるところ)をプレビューで繰り返し再生する
        .onAppear { player?.startLoop(loopRange) }
        .onChange(of: side) { _, _ in player?.startLoop(loopRange) }
        .onChange(of: overlay.transitionIn) { _, _ in player?.startLoop(loopRange) }
        .onChange(of: overlay.transitionOut) { _, _ in player?.startLoop(loopRange) }
        .onDisappear { player?.stopLoop() }
    }
}
