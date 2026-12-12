import Foundation
import CoreGraphics

// =====================================================================
// オーバーレイ(Bロール / ワイプ(PiP) / 写真クリップ / Ken Burns)のモデル。
// メイントラックの上に重ねて表示する素材を表す。描画(コンポジタ)と
// タイムライン UI は別ファイルで実装する。
// =====================================================================

// MARK: - 正規化矩形

/// 正規化矩形(0...1、原点左上)。キャンバスやソース画像に対する相対位置・サイズ
struct NormalizedRect: Equatable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    /// 全面(0,0,1,1)
    static let full = NormalizedRect(x: 0, y: 0, width: 1, height: 1)

    var minX: Double { x }
    var minY: Double { y }
    var maxX: Double { x + width }
    var maxY: Double { y + height }
    var midX: Double { x + width / 2 }
    var midY: Double { y + height / 2 }
    var isFull: Bool { self == .full }

    /// 線形補間(t = 0 で self、t = 1 で other)。t は 0...1 に丸める
    func interpolated(to other: NormalizedRect, t: Double) -> NormalizedRect {
        let k = t.isFinite ? min(max(t, 0), 1) : 0
        return NormalizedRect(x: x + (other.x - x) * k,
                              y: y + (other.y - y) * k,
                              width: width + (other.width - width) * k,
                              height: height + (other.height - height) * k)
    }

    /// 0...1 の範囲に収めた矩形(幅・高さは最小 0.01)
    func clamped() -> NormalizedRect {
        let w = min(max(width, 0.01), 1)
        let h = min(max(height, 0.01), 1)
        let px = min(max(x, 0), 1 - w)
        let py = min(max(y, 0), 1 - h)
        return NormalizedRect(x: px, y: py, width: w, height: h)
    }

    /// オーバーレイの枠の一辺の上限(画面の 3 倍まで大きくできる。はみ出した分は映らない)
    static let maxOverlaySide: Double = 3

    /// 動かすとき用: 大きさは画面の 3 倍まで、位置は枠の中心が画面の中にある所まで(枠は画面の外へはみ出せる)
    func movable() -> NormalizedRect {
        let w = min(max(width, 0.01), Self.maxOverlaySide)
        let h = min(max(height, 0.01), Self.maxOverlaySide)
        let cx = min(max(x + width / 2, 0), 1)
        let cy = min(max(y + height / 2, 0), 1)
        return NormalizedRect(x: cx - w / 2, y: cy - h / 2, width: w, height: h)
    }

    /// 実ピクセルサイズに展開した CGRect(原点左上)
    func rect(in size: CGSize) -> CGRect {
        CGRect(x: CGFloat(x) * size.width,
               y: CGFloat(y) * size.height,
               width: CGFloat(width) * size.width,
               height: CGFloat(height) * size.height)
    }
}

// MARK: - 収め方

enum OverlayFit: String, CaseIterable, Identifiable {
    /// 枠いっぱいに埋める(はみ出しはクロップ)
    case fill
    /// 枠内に収める(余白あり)
    case fit

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .fill: return String(localized: "枠いっぱい")
        case .fit: return String(localized: "全体が見える")
        }
    }
}

// MARK: - Ken Burns(静止画のゆっくりしたズーム・パン)

struct KenBurns: Equatable {
    var enabled: Bool = false
    /// 開始時に表示するソース画像上の範囲(正規化)
    var startCrop: NormalizedRect = .full
    /// 終了時に表示するソース画像上の範囲(正規化)
    var endCrop: NormalizedRect = NormalizedRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)

    init(enabled: Bool = false,
         startCrop: NormalizedRect = .full,
         endCrop: NormalizedRect = NormalizedRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)) {
        self.enabled = enabled
        self.startCrop = startCrop
        self.endCrop = endCrop
    }

    /// 進行度 progress(0...1)での表示範囲。無効なら全面
    func crop(at progress: Double) -> NormalizedRect {
        guard enabled else { return .full }
        return startCrop.interpolated(to: endCrop, t: progress)
    }

    /// ズームイン(全面 → 中央 80%)
    static let zoomIn = KenBurns(enabled: true,
                                 startCrop: .full,
                                 endCrop: NormalizedRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8))
    /// ズームアウト(中央 80% → 全面)
    static let zoomOut = KenBurns(enabled: true,
                                  startCrop: NormalizedRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8),
                                  endCrop: .full)
    /// 左から右へパン(高さ 85%)
    static let panLeftToRight = KenBurns(enabled: true,
                                         startCrop: NormalizedRect(x: 0, y: 0.075, width: 0.85, height: 0.85),
                                         endCrop: NormalizedRect(x: 0.15, y: 0.075, width: 0.85, height: 0.85))
}

// MARK: - オーバーレイクリップ

/// メイントラックの上に重ねる動画または写真
struct OverlayClip: Identifiable, Equatable {
    var id = UUID()
    /// アプリ内(mediaDirectory)にコピー済みのファイル
    var url: URL
    var isImage: Bool
    var name: String
    /// 元素材のピクセルサイズ(写真は EXIF 向きを反映済み)
    var naturalSize: CGSize
    /// 動画の回転。写真は identity
    var preferredTransform: CGAffineTransform
    /// 動画: 素材の長さ(秒)。写真: 3600 のような十分大きい値
    var sourceDuration: Double
    /// タイムライン上の開始(秒)
    var start: Double
    /// タイムライン上の長さ(秒)。写真: 自由。動画: (sourceDuration - sourceStart) / speed 以下
    var duration: Double
    /// 動画の素材上の開始位置(秒)
    var sourceStart: Double = 0
    /// 0.25 ... 4(1 = 等速)。写真では未使用
    var speed: Double = 1
    /// キャンバス上の配置(full = 全面を覆う Bロール、小さければワイプ)
    var frame: NormalizedRect = .full
    /// 枠の中心まわりの回転(度、時計回りが正)。キーフレームがあればそちらが優先
    var rotation: Double = 0
    var fit: OverlayFit = .fit
    /// 0 ... 1
    var opacity: Double = 1
    /// 角丸半径。min(キャンバス幅, 高さ) に対する比率 0 ... 0.5
    var cornerRadius: Double = 0
    /// 0 ... 1。Bロールは通常ミュート(0)、ワイプ動画は音声ありでもよい
    var volume: Float = 0
    var kenBurns = KenBurns()
    var filter = FilterSettings()
    /// フェードイン/アウト(秒)
    var fadeIn: Double = 0.3
    var fadeOut: Double = 0.3
    /// 位置・大きさ・回転・不透明度のキーフレーム(start からの相対秒)
    var keyframes: [Keyframe] = []
    /// 乗算・スクリーンなどのブレンド(CoreImage のフィルター名。nil = 通常)
    var blendMode: String? = nil
    /// タイムラインで選んだ段(0 = V2。nil = 時間の重なりで自動)。重なる部品があればその上の段へずれる(TimelineMetrics.overlayLanes)
    var lane: Int? = nil
    /// マスク(Phase4Models.swift)
    var mask: MaskSettings = MaskSettings()
    /// 写真の 3D ズーム(奥行き情報がある場合)
    var parallax: DepthParallax = DepthParallax()
    /// 出てくるとき・消えるときのビデオトランジション(下の映像とのあいだの切り替わり。
    /// 使っている間は、その側のフェードイン/アウトは使わない)
    var transitionIn = ClipTransition()
    var transitionOut = ClipTransition()
    /// 背景を消す / クロマキー(消した部分は透明 → 下の映像が見える)
    var backgroundRemoval = BackgroundRemoval()
    /// 動く画像(GIF / APNG)の写真オーバーレイ。コマを繰り返して描く(AnimatedImageCache)
    var isAnimatedImage: Bool = false
    /// 枠の中で映す範囲(fit == .fill のとき。Ken Burns・3D ズームが無いとき)。
    /// contentCenter: 枠の中央に来る元の絵の点(左上原点の 0...1)/ contentZoom: 1...4 倍
    /// プレビューで V2 をダブルタップ → ドラッグ・ピンチ(PreviewGestureOverlay)や OverlayPairSection で変える
    var contentCenter: NormalizedPoint = .center
    var contentZoom: Double = 1
    /// 顔・人物の追いかけ(サンプルは元素材上の秒)。有効なら contentCenter の代わりにこの点を枠の中央に置く
    var reframe = ReframeTrack()
    /// 左右反転(枠の中の絵を、枠の中心で左右に入れ替える。映す範囲・ゆっくりズーム・顔の追いかけを決めたあとにかける。
    /// OverlayRenderer.image)
    var flipHorizontal: Bool = false

    init(id: UUID = UUID(),
         url: URL,
         isImage: Bool,
         name: String,
         naturalSize: CGSize,
         preferredTransform: CGAffineTransform = .identity,
         sourceDuration: Double,
         start: Double,
         duration: Double) {
        self.id = id
        self.url = url
        self.isImage = isImage
        self.name = name
        self.naturalSize = naturalSize
        self.preferredTransform = preferredTransform
        self.sourceDuration = sourceDuration
        self.start = start
        self.duration = duration
    }

    /// タイムライン上の終了(秒)
    var end: Double { start + duration }

    /// 回転を反映した表示サイズ
    var displaySize: CGSize { orientedSize(naturalSize: naturalSize, transform: preferredTransform) }

    /// 動画の場合に許される最大のタイムライン長(秒)。写真は無制限(.infinity)
    var maxDuration: Double {
        if isImage { return .infinity }
        let remaining = max(0, sourceDuration - sourceStart)
        return remaining / max(speed, 0.01)
    }

    /// 動画の素材上の終了位置(秒)
    var sourceEnd: Double {
        if isImage { return sourceStart + duration }
        return min(sourceDuration, sourceStart + duration * speed)
    }

    /// 全面を覆う Bロールかどうか(ワイプではない)
    var coversCanvas: Bool { frame.isFull && fit == .fill && opacity >= 0.999 }

    /// タイムライン時刻 time がこのクリップの範囲内か
    func contains(timelineTime time: Double) -> Bool {
        time >= start && time < end
    }

    /// タイムライン時刻 time におけるフェードを含む不透明度(0 ... opacity)
    func effectiveOpacity(at time: Double) -> Double {
        guard duration > 0 else { return 0 }
        let local = time - start
        guard local >= 0, local <= duration else { return 0 }
        var factor = 1.0
        // トランジションを使う側はフェードしない(トランジションで出入りする)
        let fadeInSeconds = transitionIn.isActive ? 0 : fadeIn
        let fadeOutSeconds = transitionOut.isActive ? 0 : fadeOut
        if fadeInSeconds > 0, local < fadeInSeconds {
            factor = min(factor, local / fadeInSeconds)
        }
        if fadeOutSeconds > 0, duration - local < fadeOutSeconds {
            factor = min(factor, (duration - local) / fadeOutSeconds)
        }
        return max(0, min(1, factor)) * max(0, min(1, opacity))
    }

    /// 動画の場合、duration を素材の残り長さに収める
    mutating func clampDurationToSource() {
        guard !isImage else { return }
        duration = min(duration, maxDuration)
        if duration < 0 { duration = 0 }
    }

    /// 素材の縦横比(表示の向き)に合わせて frame の中に収めた枠(中心は同じ)。canvasAspect = キャンバスの幅 / 高さ。
    /// 「全体が見える」の枠を中身と同じ大きさにする(枠の余白が無くなるだけで、見た目は変わらない)
    func aspectFitted(_ frame: NormalizedRect, canvasAspect: Double) -> NormalizedRect {
        let source = displaySize
        guard source.width > 0, source.height > 0, canvasAspect > 0,
              frame.width > 0, frame.height > 0 else { return frame }
        // 正規化した枠の幅 / 高さを、素材の縦横比に合わせる
        let target = Double(source.width / source.height) / canvasAspect
        var w = frame.width
        var h = frame.height
        if w / h > target {
            w = h * target
        } else {
            h = w / target
        }
        return NormalizedRect(x: frame.midX - w / 2, y: frame.midY - h / 2, width: w, height: h)
    }

    /// 新しい ID を持つ複製
    func duplicated() -> OverlayClip {
        var copy = self
        copy.id = UUID()
        return copy
    }

    static func == (lhs: OverlayClip, rhs: OverlayClip) -> Bool {
        lhs.id == rhs.id
            && lhs.url == rhs.url
            && lhs.isImage == rhs.isImage
            && lhs.name == rhs.name
            && lhs.naturalSize == rhs.naturalSize
            && lhs.preferredTransform == rhs.preferredTransform
            && lhs.sourceDuration == rhs.sourceDuration
            && lhs.start == rhs.start
            && lhs.duration == rhs.duration
            && lhs.sourceStart == rhs.sourceStart
            && lhs.speed == rhs.speed
            && lhs.frame == rhs.frame
            && lhs.rotation == rhs.rotation
            && lhs.fit == rhs.fit
            && lhs.opacity == rhs.opacity
            && lhs.cornerRadius == rhs.cornerRadius
            && lhs.volume == rhs.volume
            && lhs.kenBurns == rhs.kenBurns
            && lhs.filter == rhs.filter
            && lhs.fadeIn == rhs.fadeIn
            && lhs.keyframes == rhs.keyframes
            && lhs.blendMode == rhs.blendMode
            && lhs.mask == rhs.mask
            && lhs.parallax == rhs.parallax
            && lhs.fadeOut == rhs.fadeOut
            && lhs.transitionIn == rhs.transitionIn
            && lhs.transitionOut == rhs.transitionOut
            && lhs.backgroundRemoval == rhs.backgroundRemoval
            && lhs.isAnimatedImage == rhs.isAnimatedImage
            && lhs.contentCenter == rhs.contentCenter
            && lhs.contentZoom == rhs.contentZoom
            && lhs.reframe == rhs.reframe
            && lhs.flipHorizontal == rhs.flipHorizontal
            // 段(重なり順)も変更として扱う(比べていないと、段だけ動かしたときにプレビュー・自動保存・元に戻すに入らなかった)
            && lhs.lane == rhs.lane
    }
}

// MARK: - 不透明度・位置とキーフレーム

/// キーフレーム(トラッキングを含む)があると、描画は基本の不透明度・枠の中心ではなくキーの値を使う。
/// スライダー・位置チップ・プリセットが基本の値だけを書くと、数字だけ変わって映像が変わらなかったので、キーにも同じ変更を入れる
extension Keyframe {
    /// 不透明度を old → new に変えたときのキーの列。全部のキーが同じ値なら new にそろえ、違えば同じ比率で直す
    static func opacityChanged(_ keyframes: [Keyframe], from old: Double, to new: Double) -> [Keyframe] {
        guard !keyframes.isEmpty else { return keyframes }
        let target = min(max(new, 0), 1)
        let first = keyframes[0].opacity
        let uniform = keyframes.allSatisfy { abs($0.opacity - first) < 0.001 }
        return keyframes.map { key in
            var k = key
            if uniform || old < 0.001 {
                k.opacity = target
            } else {
                k.opacity = min(max(key.opacity * target / old, 0), 1)
            }
            return k
        }
    }
}

extension OverlayClip {
    /// 不透明度(スライダー・リセット用)。キーフレームがあれば各キーの不透明度も直す
    var keyedOpacity: Double {
        get { opacity }
        set {
            let value = min(max(newValue, 0), 1)
            keyframes = Keyframe.opacityChanged(keyframes, from: opacity, to: value)
            opacity = value
        }
    }

    /// 枠(位置チップ・プリセット用)。キーフレームがあれば、各キーの中心も枠の中心と同じだけ動かす
    var keyedFrame: NormalizedRect {
        get { frame }
        set {
            let dx = newValue.midX - frame.midX
            let dy = newValue.midY - frame.midY
            if !keyframes.isEmpty, abs(dx) > 0.000_001 || abs(dy) > 0.000_001 {
                keyframes = keyframes.map { key in
                    var k = key
                    k.center = NormalizedPoint(x: key.center.x + dx, y: key.center.y + dy)
                    return k
                }
            }
            frame = newValue
        }
    }
}

extension TextClip {
    /// 不透明度(スライダー・リセット用)。キーフレームがあれば各キーの不透明度も直す
    var keyedOpacity: Double {
        get { opacity }
        set {
            let value = min(max(newValue, 0), 1)
            keyframes = Keyframe.opacityChanged(keyframes, from: opacity, to: value)
            opacity = value
        }
    }
}

// MARK: - プリセット

enum OverlayPreset: String, CaseIterable, Identifiable {
    /// 全面を覆う Bロール(音声なし、インタビュー音声は続く)
    case bRollFull
    /// 右上の小さなワイプ
    case pipSmallCorner
    /// 左半分
    case splitLeft

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .bRollFull: return String(localized: "全面に差し替え")
        case .pipSmallCorner: return String(localized: "右上に小窓")
        case .splitLeft: return String(localized: "左半分")
        }
    }

    /// このプリセットの配置
    var frame: NormalizedRect {
        switch self {
        case .bRollFull: return .full
        case .pipSmallCorner: return NormalizedRect(x: 0.62, y: 0.06, width: 0.33, height: 0.25)
        case .splitLeft: return NormalizedRect(x: 0, y: 0, width: 0.5, height: 1)
        }
    }

    /// 配置・収め方・フェード・音量をオーバーレイに適用する(時間や素材情報は変更しない)
    func apply(to overlay: inout OverlayClip) {
        overlay.frame = frame
        switch self {
        case .bRollFull:
            overlay.fit = .fit
            overlay.fadeIn = 0.5
            overlay.fadeOut = 0.5
            // 音量は変えない(V2・V3 にも音声入りの動画を置けるように。要らなければ音量・リンク解除で)
            overlay.cornerRadius = 0
        case .pipSmallCorner:
            overlay.fit = .fit
            overlay.fadeIn = 0.3
            overlay.fadeOut = 0.3
            overlay.cornerRadius = 0.03
        case .splitLeft:
            overlay.fit = .fit
            overlay.fadeIn = 0.3
            overlay.fadeOut = 0.3
            overlay.cornerRadius = 0
        }
    }
}
