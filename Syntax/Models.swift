import Foundation
import AVFoundation
import SwiftUI
import Observation

// =====================================================================
// アプリ全体の「契約」となる型定義。
// 他のファイルはここで定義された型・プロパティ名に合わせて実装する。
// =====================================================================

// MARK: - 共通ヘルパー

/// preferredTransform(回転)を反映した実際の表示サイズ
func orientedSize(naturalSize: CGSize, transform: CGAffineTransform) -> CGSize {
    let rect = CGRect(origin: .zero, size: naturalSize).applying(transform)
    return CGSize(width: abs(rect.width), height: abs(rect.height))
}

// MARK: - フィルタ

enum FilterPreset: String, CaseIterable, Identifiable {
    // 宣言の順番がそのままカラープリセットの一覧の順番。rawValue(case 名)は保存に使うので、名前は変えない
    case none
    // 雰囲気の色
    case cinematic, goldenHour, airy, nostalgic, summer, pink, retroPop, warmFilm, coolFilm, forest, moody, nightCity, cyber
    // 定番の色
    case vivid, chrome, fade, instant, process, transfer, cool, warm, vignette, bleachBypass
    // 白黒・セピア
    case mono, noir, tonal, silver, softMono, sepia

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .none: return String(localized: "なし")
        case .mono: return String(localized: "モノクロ")
        case .noir: return String(localized: "ノワール")
        case .sepia: return String(localized: "セピア")
        case .chrome: return String(localized: "クローム")
        case .fade: return String(localized: "フェード")
        case .instant: return String(localized: "インスタント")
        case .process: return String(localized: "プロセス")
        case .transfer: return String(localized: "トランスファー")
        case .tonal: return String(localized: "トーナル")
        case .vivid: return String(localized: "ビビッド")
        case .cool: return String(localized: "クール")
        case .warm: return String(localized: "ウォーム")
        case .vignette: return String(localized: "ビネット")
        case .cinematic: return String(localized: "映画風")
        case .goldenHour: return String(localized: "夕陽")
        case .airy: return String(localized: "透明感")
        case .nostalgic: return String(localized: "エモい")
        case .summer: return String(localized: "夏")
        case .pink: return String(localized: "ピンク")
        case .retroPop: return String(localized: "レトロポップ")
        case .warmFilm: return String(localized: "暖色フィルム")
        case .coolFilm: return String(localized: "寒色フィルム")
        case .forest: return String(localized: "フォレスト")
        case .moody: return String(localized: "ムーディー")
        case .nightCity: return String(localized: "夜の街")
        case .cyber: return String(localized: "サイバー")
        case .bleachBypass: return String(localized: "銀残し")
        case .silver: return String(localized: "シルバー")
        case .softMono: return String(localized: "ふんわり白黒")
        }
    }
}

struct ColorAdjustments: Equatable {
    /// -0.5 ... 0.5 (0 = 変更なし)
    var brightness: Double = 0
    /// 0.5 ... 1.5 (1 = 変更なし)
    var contrast: Double = 1
    /// 0 ... 2 (1 = 変更なし)
    var saturation: Double = 1
    /// -2 ... 2 EV (0 = 変更なし)
    var exposure: Double = 0
    /// -1 ... 1 (0 = 変更なし、負で青く、正で暖かく)
    var temperature: Double = 0
    /// -1 ... 1 (0 = 変更なし、負で明部を抑え、正で明部だけを持ち上げる)
    var highlights: Double = 0
    /// -1 ... 1 (0 = 変更なし、正で暗部を持ち上げる)
    var shadows: Double = 0
    /// 0 ... 1 (0 = 変更なし)
    var sharpness: Double = 0

    var isIdentity: Bool {
        brightness == 0 && contrast == 1 && saturation == 1 && exposure == 0 && temperature == 0
            && highlights == 0 && shadows == 0 && sharpness == 0
    }
}

struct FilterSettings: Equatable {
    var preset: FilterPreset = .none
    /// 0 ... 1
    var intensity: Double = 1
    var adjustments = ColorAdjustments()
    var hsl = HSLAdjustment()
    /// 読み込んだ LUT(.cube)のファイル名(MediaStore.mediaDirectory/LUTs 内)。設定時は preset より優先
    var lutFileName: String? = nil
    /// LUT の強さ 0...1
    var lutIntensity: Double = 1

    var isIdentity: Bool { (preset == .none || intensity <= 0) && adjustments.isIdentity && hsl.isIdentity && lutFileName == nil }
}

// MARK: - マルチカム(複数台カメラ切替)

/// アングルの音声同期の状態
enum AngleSyncState: String {
    /// 音声で合わせて、信頼度が高い
    case synced
    /// 音声で合わせたが、確かめたほうがよい
    case needsCheck = "check"
    /// 手で合わせた
    case manual
    /// メインの素材を置き換えたので、合わせ直しが必要
    case stale
}

/// メインクリップと同時に撮影した別アングル素材
struct CameraAngle: Identifiable, Equatable {
    let id: UUID
    let url: URL
    let duration: Double
    let naturalSize: CGSize
    let preferredTransform: CGAffineTransform
    var thumbnail: UIImage?
    var name: String
    /// アングル素材上の時刻 = offset + rate × メインクリップ素材上の時刻(秒)
    var offset: Double
    /// 時計のずれの補正(撮った機器どうしの時計の進み方の違い。1 = 補正なし)
    var rate: Double
    /// 音声トラックがあるか(nil = 調べていない。古いプロジェクト)
    var hasAudio: Bool?
    /// 音声同期の状態(nil = まだ合わせていない)
    var syncState: AngleSyncState?
    /// 別のアングルの音で合わせたときの、そのアングルの id
    var syncReferenceID: UUID?

    init(id: UUID = UUID(), url: URL, duration: Double, naturalSize: CGSize,
         preferredTransform: CGAffineTransform, thumbnail: UIImage?, name: String, offset: Double = 0,
         rate: Double = 1, hasAudio: Bool? = nil, syncState: AngleSyncState? = nil, syncReferenceID: UUID? = nil) {
        self.id = id
        self.url = url
        self.duration = duration
        self.naturalSize = naturalSize
        self.preferredTransform = preferredTransform
        self.thumbnail = thumbnail
        self.name = name
        self.offset = offset
        self.rate = rate
        self.hasAudio = hasAudio
        self.syncState = syncState
        self.syncReferenceID = syncReferenceID
    }

    var displaySize: CGSize { orientedSize(naturalSize: naturalSize, transform: preferredTransform) }

    /// メインクリップ素材上の時刻 t に対応するアングル素材上の時刻
    func angleTime(atMain t: Double) -> Double { offset + rate * t }

    /// アングル素材上の時刻 a に対応するメインクリップ素材上の時刻
    func mainTime(atAngle a: Double) -> Double { (a - offset) / max(rate, 1e-6) }

    /// メインの時刻 t での見かけのずれ(アングルの時刻 − メインの時刻)
    func localOffset(atMain t: Double) -> Double { angleTime(atMain: t) - t }

    /// 保存値の rate を安全な範囲に収める(読めない値・極端な値は補正なし)
    static func sanitizedRate(_ rate: Double?) -> Double {
        guard let rate, rate.isFinite, rate >= 0.995, rate <= 1.005 else { return 1 }
        return rate
    }

    static func == (lhs: CameraAngle, rhs: CameraAngle) -> Bool {
        lhs.id == rhs.id && lhs.offset == rhs.offset && lhs.name == rhs.name
            && lhs.rate == rhs.rate && lhs.hasAudio == rhs.hasAudio
            && lhs.syncState == rhs.syncState && lhs.syncReferenceID == rhs.syncReferenceID
    }

    /// 合成に関わる時刻の対応が同じか(同期の状態の印は問わない)
    func hasSameTiming(as other: CameraAngle) -> Bool {
        id == other.id && url == other.url && offset == other.offset && rate == other.rate
    }
}

/// アングル切替点
struct AngleSwitch: Identifiable, Equatable {
    var id = UUID()
    /// メインクリップの元素材上の時刻(秒)。この時刻以降 angle を使う
    var time: Double
    /// 0 = メインクリップ自身、1以上 = angles[angle - 1]
    var angle: Int
}

struct MulticamInfo: Equatable {
    var angles: [CameraAngle] = []
    /// time 昇順(sortSwitches() で整える)
    var switches: [AngleSwitch] = []

    var isActive: Bool { !angles.isEmpty }

    /// 元素材上の時刻 sourceTime で使うアングル番号(0 = メイン)
    func angleIndex(at sourceTime: Double) -> Int {
        var current = 0
        for s in switches where s.time <= sourceTime {
            current = s.angle
        }
        return min(max(current, 0), angles.count)
    }

    mutating func sortSwitches() {
        switches.sort { $0.time < $1.time }
    }

    /// 元素材の範囲 [start, end) のカメラを angle にする(0 = メイン)。範囲の外の見え方は変えない。
    /// タイムラインのカメラのトラック(V2・V3 …)で、区間のカメラを変える・消すときに使う
    mutating func setAngle(_ angle: Int, from start: Double, to end: Double) {
        guard end > start else { return }
        let target = min(max(angle, 0), angles.count)
        // 範囲の直後に映っているカメラ(範囲の終わりで元に戻す)
        let after = angleIndex(at: end)
        switches.removeAll { $0.time >= start - 1e-6 && $0.time < end - 1e-6 }
        switches.append(AngleSwitch(time: start, angle: target))
        if !switches.contains(where: { abs($0.time - end) < 1e-6 }) {
            switches.append(AngleSwitch(time: end, angle: after))
        }
        sortSwitches()
        // 直前と同じカメラへの切替は要らないので外す
        var cleaned: [AngleSwitch] = []
        var current = 0
        for s in switches {
            let a = min(max(s.angle, 0), angles.count)
            if a == current { continue }
            cleaned.append(s)
            current = a
        }
        switches = cleaned
    }
}

// MARK: - クリップ

struct Clip: Identifiable, Equatable {
    func splitFailure(atSourceTime t: Double) -> String? {
        if isReversed && reversedURL != nil {
            return String(localized: "逆再生中のクリップでは使えません")
        }
        let fast = !isStill && !speedCurve.enabled && speed > 4
        let margin = isStill ? 0.1 : (fast ? 0.1 * speed : 0.2)
        if t > startTime + margin && t < endTime - margin { return nil }
        if fast {
            return String(localized: "早送りのクリップは、端からもう少し離して分割してください")
        }
        return isStill
            ? String(localized: "クリップの端に近すぎます。端から0.1秒以上離してください")
            : String(localized: "クリップの端に近すぎます。端から0.2秒以上離してください")
    }
    let id: UUID
    let url: URL
    /// 元素材全体の長さ(秒)
    let duration: Double
    let naturalSize: CGSize
    let preferredTransform: CGAffineTransform
    let hasAudio: Bool
    var thumbnail: UIImage?
    var name: String
    /// トリミング範囲(元素材上の秒)
    var startTime: Double
    var endTime: Double
    /// 0.25 ... 4 (1 = 等速)
    var speed: Double
    var filter: FilterSettings
    var multicam: MulticamInfo
    var isMuted: Bool
    /// 音量そろえのゲイン、Jカット・Lカット(AudioTrackModels.swift)
    var audio: ClipAudioSettings
    /// このクリップの終わりから次のクリップへのトランジション
    var transition: ClipTransition
    /// イン・アウトのアニメーション
    var animation: ClipAnimation
    /// 切り抜き・回転・反転・ズーム
    var geometry: ClipGeometry
    /// 速度カーブ(enabled のとき speed より優先)
    var speedCurve: SpeedCurve
    /// 逆再生(reversedURL に逆再生済みファイルがあるときだけ有効)
    var isReversed: Bool
    var reversedURL: URL?
    /// 逆再生ファイルが元素材のどこからどこまでを逆にしたものか(秒。1.12.109 から使っている範囲と前後 1 秒だけ作る)。
    /// nil は前の版で元素材全体から作ったファイル
    var reversedRange: ClosedRange<Double>?
    /// 静止画クリップ(写真・フリーズフレーム)。設定時は url は無視され、この画像を表示する。hasAudio は false
    var stillImageURL: URL?
    /// マスク(Phase4Models.swift)
    var mask: MaskSettings
    /// 自動リフレーム(人物追尾)の解析結果
    var reframe: ReframeTrack
    /// 手ぶれ補正の解析結果
    var stabilization: StabilizationTrack
    /// ノイズ除去・美肌・簡易高画質化
    var enhance: ClipEnhancements
    /// 静止画クリップの 3D ズーム(奥行き情報がある写真のみ)
    var parallax: DepthParallax
    /// 人物・被写体だけパッと光らせる(SubjectFlashModels.swift)
    var subjectFlash: SubjectFlash = SubjectFlash()
    /// キーフレーム(位置・大きさ・回転・不透明度。時刻は元素材上の秒。ClipKeyframeModels.swift)
    var keyframes: [Keyframe] = []
    /// なめらかスロー(コマを作って足した動画。ClipKeyframeModels.swift)
    var flowSlow: FlowSlowMotion = FlowSlowMotion()
    /// 背景を消す / クロマキー(BackgroundRemovalModels.swift)
    var backgroundRemoval: BackgroundRemoval = BackgroundRemoval()
    /// レタッチ(顔の形・メイク・体型。RetouchModels.swift)
    var retouch: ClipRetouch = ClipRetouch()
    /// 自動字幕の言語(このクリップだけ英語・訳付きなど。nil なら字幕を作るときに選んだ言語)
    var captionLanguage: CaptionLanguage? = nil
    /// 音声のフェードイン・フェードアウト(秒、0〜3。0 = なし。トランジションの重なりより長いときだけ効く)
    var audioFadeIn: Double = 0
    var audioFadeOut: Double = 0

    init(id: UUID = UUID(), url: URL, duration: Double, naturalSize: CGSize,
         preferredTransform: CGAffineTransform, hasAudio: Bool, thumbnail: UIImage?, name: String) {
        self.id = id
        self.url = url
        self.duration = duration
        self.naturalSize = naturalSize
        self.preferredTransform = preferredTransform
        self.hasAudio = hasAudio
        self.thumbnail = thumbnail
        self.name = name
        self.startTime = 0
        self.endTime = duration
        self.speed = 1
        self.filter = FilterSettings()
        self.multicam = MulticamInfo()
        self.isMuted = false
        self.audio = ClipAudioSettings()
        self.transition = ClipTransition()
        self.animation = ClipAnimation()
        self.geometry = ClipGeometry()
        self.speedCurve = SpeedCurve()
        self.isReversed = false
        self.reversedURL = nil
        self.reversedRange = nil
        self.stillImageURL = nil
        self.mask = MaskSettings()
        self.reframe = ReframeTrack()
        self.stabilization = StabilizationTrack()
        self.enhance = ClipEnhancements()
        self.parallax = DepthParallax()
    }

    /// トリミング後の長さ(元素材の秒)
    var trimmedDuration: Double { max(0, endTime - startTime) }
    /// 速度を反映した出力上の長さ(秒)
    var outputDuration: Double {
        if speedCurve.enabled { return speedCurve.outputDuration(trimmed: trimmedDuration) }
        return trimmedDuration / max(speed, 0.01)
    }
    var isStill: Bool { stillImageURL != nil }
    var isTrimmed: Bool { startTime > 0.001 || endTime < duration - 0.001 }
    var displaySize: CGSize { orientedSize(naturalSize: naturalSize, transform: preferredTransform) }

    /// 新しい ID を持つ複製
    func duplicated() -> Clip {
        var copy = Clip(url: url, duration: duration, naturalSize: naturalSize,
                        preferredTransform: preferredTransform, hasAudio: hasAudio,
                        thumbnail: thumbnail, name: name)
        copy.startTime = startTime
        copy.endTime = endTime
        copy.speed = speed
        copy.filter = filter
        copy.multicam = multicam
        copy.isMuted = isMuted
        copy.audio = audio
        copy.transition = transition
        copy.animation = animation
        copy.geometry = geometry
        copy.speedCurve = speedCurve
        copy.isReversed = isReversed
        copy.reversedURL = reversedURL
        copy.reversedRange = reversedRange
        copy.stillImageURL = stillImageURL
        copy.mask = mask
        copy.reframe = reframe
        copy.stabilization = stabilization
        copy.enhance = enhance
        copy.parallax = parallax
        copy.subjectFlash = subjectFlash
        copy.keyframes = keyframes.map { key in
            var k = key
            k.id = UUID()
            return k
        }
        copy.flowSlow = flowSlow
        copy.backgroundRemoval = backgroundRemoval
        copy.retouch = retouch
        copy.audioFadeIn = audioFadeIn
        copy.audioFadeOut = audioFadeOut
        // 抜けていたので、分割したクリップを「分割を戻す」でつなげなかった
        copy.captionLanguage = captionLanguage
        return copy
    }

    /// original の元素材 lower...upper だけを使う切れ端にする(分割・無音カット・言いよどみカットなど)。
    /// startTime・endTime を合わせ、時間で持っている設定を切れ端に合わせる:
    /// - 速度カーブ: 位置はトリミング範囲の中の 0...1 なので、その部分だけに切り分ける(同じ素材の位置で同じ速さ)。
    ///   前はそのまま写していたため、切れ端ごとに曲線全体をなぞり、スローが何か所にも分かれていた
    /// - 被写体フラッシュ: 時刻は「クリップの出力上の先頭からの秒」なので、光り始めがこの切れ端にあるときだけ残し、
    ///   切れ端の先頭からの秒にする。前は後ろの切れ端でも同じ秒にもう一度光っていた
    /// flashFrom: この切れ端の直前に取り除いた区間の始まり(元素材の秒。先頭の切れ端は元の startTime)。
    /// 取り除いた区間で光り始めるフラッシュ(既定の「クリップの始まり」で先頭の無音を切ったときなど)は、この切れ端の先頭で光らせる
    mutating func restrictToSource(_ lower: Double, _ upper: Double, of original: Clip,
                                   flashFrom claimStart: Double? = nil) {
        startTime = lower
        endTime = upper
        let trimmed = original.trimmedDuration
        if original.speedCurve.enabled, trimmed > 0 {
            speedCurve = original.speedCurve.part(from: (lower - original.startTime) / trimmed,
                                                  to: (upper - original.startTime) / trimmed)
        }
        if original.subjectFlash.enabled {
            let head = original.outputOffset(atSourceTime: lower)
            let tail = original.outputOffset(atSourceTime: upper)
            let claim = claimStart.map { original.outputOffset(atSourceTime: $0) } ?? head
            let time = original.subjectFlash.time
            if time >= min(claim, head) - 0.0005, time < tail {
                subjectFlash.time = max(0, time - head)
            } else {
                subjectFlash.enabled = false
                subjectFlash.time = 0
            }
        }
        // 手ぶれ補正・リフレームの解析結果は、この切れ端が使う範囲(と前後の余白)だけを残す。
        // 前は切れ端ごとに元のクリップ全体の分を持ち、長いクリップを細かく切ると保存ファイルが何十 MB にもなっていた。
        // 余白より外まで端を伸ばしたところには補正がかからない(「もう一度調べる」で調べ直せる)
        stabilization.samples = Clip.samplesTrimmed(stabilization.samples, from: lower, to: upper, time: { $0.time })
        reframe.samples = Clip.samplesTrimmed(reframe.samples, from: lower, to: upper, time: { $0.time })
    }

    /// 切れ端に残す解析結果の余白(秒。端を少し伸ばし直しても補正が続くように、前後にこれだけ残す)
    static let analysisSampleMargin: Double = 3

    /// 時刻順のサンプル列から、元素材の lower...upper と前後の余白の分だけを残す。
    /// 範囲のすぐ外の 1 つずつも残すので、範囲の中の補間は変わらない。範囲がサンプルの外にあるときも端の 2 つは残す
    /// (補正が「あり」のままになり、前と同じく端の値が使われる)
    private static func samplesTrimmed<T>(_ samples: [T], from lower: Double, to upper: Double,
                                          time: (T) -> Double) -> [T] {
        guard samples.count > 2 else { return samples }
        let low = lower - analysisSampleMargin
        let high = upper + analysisSampleMargin
        var firstIndex = samples.firstIndex(where: { time($0) >= low }) ?? (samples.count - 1)
        var lastIndex = samples.lastIndex(where: { time($0) <= high }) ?? 0
        firstIndex = max(0, firstIndex - 1)
        lastIndex = min(samples.count - 1, lastIndex + 1)
        guard firstIndex < lastIndex else { return samples }
        return Array(samples[firstIndex...lastIndex])
    }

    /// 途中で切った端をふつうのカットにする(head: 先頭が切れ目、tail: 終わりが切れ目)。
    /// 切れ目に元のトランジション・J/L カット・フェード・アニメーションが付くと、切れ目ごとに重なって後ろがずれたり、
    /// 音が途切れたり、登場の動きが繰り返されたりする
    mutating func clearCutEdges(head: Bool, tail: Bool) {
        if tail {
            transition = ClipTransition()
            audio.audioTailOut = 0
            audioFadeOut = 0
            animation.outType = .none
        }
        if head {
            audio.audioLeadIn = 0
            audioFadeIn = 0
            animation.inType = .none
        }
    }

    static func == (lhs: Clip, rhs: Clip) -> Bool {
        lhs.id == rhs.id
            // 「置き換え」は同じ id のまま中身のファイルだけが変わる。ファイルと長さを比べていなかったので、
            // 同じ名前のファイルで置き換えると「変わっていない」扱いになり、プレビューが古いまま・保存されない・
            // 「元に戻す」が 1 つ前の操作を戻す、になっていた
            && lhs.url == rhs.url
            && lhs.duration == rhs.duration
            && lhs.captionLanguage == rhs.captionLanguage
            && lhs.startTime == rhs.startTime
            && lhs.endTime == rhs.endTime
            && lhs.speed == rhs.speed
            && lhs.filter == rhs.filter
            && lhs.multicam == rhs.multicam
            && lhs.isMuted == rhs.isMuted
            && lhs.audio == rhs.audio
            && lhs.transition == rhs.transition
            && lhs.animation == rhs.animation
            && lhs.geometry == rhs.geometry
            && lhs.speedCurve == rhs.speedCurve
            && lhs.isReversed == rhs.isReversed
            && lhs.reversedURL == rhs.reversedURL
            && lhs.reversedRange == rhs.reversedRange
            && lhs.stillImageURL == rhs.stillImageURL
            && lhs.mask == rhs.mask
            && lhs.reframe == rhs.reframe
            && lhs.stabilization == rhs.stabilization
            && lhs.enhance == rhs.enhance
            && lhs.parallax == rhs.parallax
            && lhs.subjectFlash == rhs.subjectFlash
            && lhs.keyframes == rhs.keyframes
            && lhs.flowSlow == rhs.flowSlow
            && lhs.backgroundRemoval == rhs.backgroundRemoval
            && lhs.retouch == rhs.retouch
            && lhs.audioFadeIn == rhs.audioFadeIn
            && lhs.audioFadeOut == rhs.audioFadeOut
            && lhs.name == rhs.name
    }
}

// MARK: - 字幕

enum SubtitlePosition: String, CaseIterable, Identifiable {
    case top, center, bottom
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .top: return String(localized: "上")
        case .center: return String(localized: "中央")
        case .bottom: return String(localized: "下")
        }
    }
}

enum SubtitleColor: String, CaseIterable, Identifiable {
    case white, yellow, cyan, black
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .white: return String(localized: "白")
        case .yellow: return String(localized: "黄")
        case .cyan: return String(localized: "水色")
        case .black: return String(localized: "黒")
        }
    }
    var uiColor: UIColor {
        switch self {
        case .white: return .white
        case .yellow: return UIColor(red: 1.0, green: 0.85, blue: 0.1, alpha: 1)
        case .cyan: return UIColor(red: 0.4, green: 0.9, blue: 1.0, alpha: 1)
        case .black: return .black
        }
    }
    var color: Color { Color(uiColor: uiColor) }
}

enum SubtitleDisplayMode: String, CaseIterable, Identifiable {
    case original, translated, both
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .original: return String(localized: "原文")
        case .translated: return String(localized: "訳文")
        case .both: return String(localized: "両方")
        }
    }
}

struct SubtitleStyle: Equatable {
    var position: SubtitlePosition = .bottom
    var color: SubtitleColor = .white
    /// 出力映像の短い辺に対する文字サイズ比(0.02 ... 0.08)。既定はシネマ風
    var sizeRatio: CGFloat = 0.034
    var hasBackground: Bool = false
    var displayMode: SubtitleDisplayMode = .original
    /// 字幕テンプレート(カラオケ風など)。words が無い cue では plain と同じ描画
    var template: CaptionTemplate = .plain
    var highlightColorHex: String = "#FFD54A"
    /// nil = システムフォント
    var fontName: String? = nil
    /// 字幕全体を 上・中央・下(position)の場所からずらす量(映像の幅・高さに対する割合。右・下が正)。
    /// プレビューで字幕をドラッグすると入る。字幕ごとの置き場所(SubtitleCue.placement)がある字幕には効かない
    var offsetX: Double = 0
    var offsetY: Double = 0
    /// 字幕が出る瞬間の音(nil = なし。CaptionSound.swift)
    var sound: CaptionSound? = nil

    /// 文字サイズ(sizeRatio)の範囲。字幕デザインのスライダーとプレビューのピンチ・つまみで同じ範囲を使う
    static let sizeRange: ClosedRange<CGFloat> = 0.02...0.12

    /// ドラッグで字幕全体をずらしているか
    var hasOffset: Bool { abs(offsetX) > 0.0005 || abs(offsetY) > 0.0005 }

    /// 上・中央・下を選び直したら、ドラッグでずらした分は戻す(選んだ場所にそのまま出るように)
    var presetPosition: SubtitlePosition {
        get { position }
        set {
            position = newValue
            offsetX = 0
            offsetY = 0
        }
    }

    /// 新しいプロジェクトのキャプション: 太字・白・太い縁取り・大きめ。
    /// 縦の動画では、SNS のボタンや説明文にかからない高さに出る(SubtitleRenderer の配置)。
    /// 保存済みのプロジェクトや、項目が欠けた古いデータの補い(SubtitleStyle())は今までの値のまま
    static let starter: SubtitleStyle = {
        var style = SubtitleStyle()
        style.sizeRatio = 0.06
        style.template = .outlineBig
        style.fontName = "HiraginoSans-W6"
        return style
    }()
}

/// 自動字幕が本文から取り除いた言いよどみ(出力タイムライン上の秒)。
/// cueStart / cueEnd は作ったときの字幕の時刻で、字幕が動いていたら words の時刻はもう使えない
struct RemovedSubtitleFillers: Equatable {
    var words: [SubtitleWord]
    var cueStart: Double
    var cueEnd: Double
}

/// 字幕1件(出力タイムライン上の秒)
struct SubtitleCue: Identifiable, Equatable {
    var id = UUID()
    var start: Double
    var end: Double
    var text: String {
        didSet { if text != oldValue { cutTimed = false } }
    }
    var translatedText: String? = nil
    /// 単語ごとの時刻(カラオケ風字幕用)。空なら不明
    var words: [SubtitleWord] = [] {
        didSet {
            if cutTimed, oldValue != words { cutTimed = false }
        }
    }
    /// 前の版の「＋訳」の印(原文と訳を 2 行で出す)。今は表示に使わない: 「表示」(原文 / 訳文 / 両方)の選択が優先。
    /// 前に保存した印は、読み込むときに「両方」へ移して外す(ProjectStore.makeSnapshotHoldingUnresolved)
    var bilingual: Bool = false
    /// 音声認識の自信が低かった言葉(要確認。直して文から消えれば出なくなる。CaptionIssues.swift)
    var doubtfulWords: [String] = []
    /// 要確認の印を「問題なし」で消した
    var issueDismissed: Bool = false
    var cutTimed = false
    var cutReview = false
    /// 自動字幕が本文から取り除いた言いよどみの時刻(言いよどみカットの候補。プロジェクトには保存しない)
    var removedFillers: RemovedSubtitleFillers? = nil
    /// この字幕だけの置き場所(映像の中での、字幕のかたまりの中心。0〜1、左上が原点)。nil なら字幕デザインの位置(上・中央・下)。
    /// プレビューで字幕をドラッグすると入る(1.12.116。SubtitleRenderer.positioned が合成とプレビューの枠の両方で使う)
    var placement: NormalizedPoint? = nil

    /// この字幕だけの見た目。nil のときは作品全体の設定を使う。
    var individualStyle: SubtitleStyle? = nil

    /// 原文・訳文の表示もこの字幕だけ指定するか。
    /// 色や大きさを変えただけでは翻訳の表示を固定しない。
    var ownsDisplayMode: Bool = false

    var duration: Double { max(0, end - start) }

    /// プレビュー・書き出し・選択枠で同じ設定を使う。
    func resolvedStyle(_ global: SubtitleStyle) -> SubtitleStyle {
        guard var local = individualStyle else { return global }
        if !ownsDisplayMode {
            local.displayMode = global.displayMode
        }
        return local
    }

    /// この字幕だけのデザインを書き込む。
    mutating func applyIndividualStyle(_ style: SubtitleStyle,
        global: SubtitleStyle) {
        var local = style
        if !ownsDisplayMode {
            local.displayMode = global.displayMode
        }
        individualStyle = local
        if words.isEmpty, local.template.needsWordTimes {
            words = SubtitleWordTiming.distribute(cue: self)
        }
    }

    /// この字幕だけ原文・訳文の表示を指定する。
    mutating func setIndividualDisplayMode(_ enabled: Bool,
        global: SubtitleStyle) {
        var local = resolvedStyle(global)
        ownsDisplayMode = enabled
        if !enabled {
            local.displayMode = global.displayMode
        }
        individualStyle = local
    }

    /// 分割した字幕などへ見た目を引き継ぐ。
    mutating func copyAppearance(from source: SubtitleCue) {
        individualStyle = source.individualStyle
        ownsDisplayMode = source.individualStyle != nil && source.ownsDisplayMode
        placement = source.placement
    }

    /// 前の字幕の個別設定を優先する。
    /// 後ろの字幕だけに設定があるときは、その設定を残す。
    mutating func inheritMergedAppearance(from other: SubtitleCue) {
        if individualStyle == nil, other.individualStyle != nil {
            individualStyle = other.individualStyle
            ownsDisplayMode = other.ownsDisplayMode
        }
        if placement == nil {
            placement = other.placement
        }
    }

    mutating func resetIndividualAppearance() {
        individualStyle = nil
        ownsDisplayMode = false
        placement = nil
    }

    /// 表示モードに応じた行(上から順)。空なら表示しない
    func displayLines(mode: SubtitleDisplayMode) -> [String] {
        let original = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let translated = (translatedText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // 「表示」の選択だけで決める(字幕ごとの印を先に見ていたので、「＋訳」の字幕は原文・訳文を選んでも 2 行のままだった)
        switch mode {
        case .original:
            return original.isEmpty ? [] : [original]
        case .translated:
            return translated.isEmpty ? (original.isEmpty ? [] : [original]) : [translated]
        case .both:
            return [original, translated].filter { !$0.isEmpty }
        }
    }
}

// MARK: - 音声

struct AudioSettings: Equatable {
    /// アプリ内にコピー済みの BGM ファイル。外したら流す範囲も全体に戻す(次の曲に前の範囲が残らないように)
    var bgmURL: URL? = nil {
        didSet {
            if bgmURL == nil {
                bgmStart = 0
                bgmEnd = nil
            }
        }
    }
    var bgmName: String? = nil
    /// BGM を流し始めるタイムライン上の秒(0 = 動画の頭から)
    var bgmStart: Double = 0
    /// BGM を止めるタイムライン上の秒(nil = 動画の最後まで)
    var bgmEnd: Double? = nil
    /// 0 ... 1
    var bgmVolume: Float = 0.5
    /// 0 ... 1
    var originalVolume: Float = 1.0
    /// 最後に BGM をフェードアウトする(長さは bgmFadeOutSeconds)
    var bgmFadeOut: Bool = true
    /// フェードアウトの長さ(秒)。bgmFadeOut が false なら使わない
    var bgmFadeOutSeconds: Double = 2
    /// 最初に BGM をフェードインする長さ(秒、0 = なし)
    var bgmFadeIn: Double = 0
    /// 曲のどこから使うか(曲の中の秒、0 = 頭から)。くり返すときは 2 回目から曲の頭に戻る
    var bgmSourceStart: Double = 0
    /// BGM のうしろで、動画の最後までずっと流す音(nil = なし。SoundBed.swift)
    var bed: SoundBed? = nil

    /// 流す範囲の最短の長さ(秒)
    static let bgmMinimumLength = 0.5

    /// 動画の一部だけに BGM を流しているか
    var bgmIsPartial: Bool { bgmStart > 0.0005 || bgmEnd != nil }

    /// 実際に BGM を流すタイムライン上の範囲(total = 動画の長さ)。範囲が動画の外なら長さ 0
    func bgmRange(total: Double) -> (start: Double, end: Double) {
        let length = max(0, total)
        let start = min(max(0, bgmStart), length)
        let end = min(max(start, bgmEnd ?? length), length)
        return (start: start, end: end)
    }

    /// 流す範囲を決める(動画の最後まで届く終わりは nil = 最後まで にする。動画を伸ばしても最後まで流れるように)
    mutating func setBGMRange(start: Double, end: Double?, total: Double) {
        let s = max(0, start)
        bgmStart = s < 0.05 ? 0 : s
        if let end, end < total - 0.05 {
            bgmEnd = max(bgmStart + Self.bgmMinimumLength, end)
        } else {
            bgmEnd = nil
        }
    }
}

// MARK: - 出力形式

enum CanvasAspect: String, CaseIterable, Identifiable {
    // 4:3 / 3:4 は後から足した(古い版で開くと、知らない値として初期値に戻る)
    case original, portrait9x16, landscape16x9, square, portrait4x5, landscape4x3, portrait3x4
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .original: return String(localized: "元のまま")
        case .portrait9x16: return String(localized: "9:16 縦")
        case .landscape16x9: return String(localized: "16:9 横")
        case .square: return String(localized: "1:1 正方形")
        case .portrait4x5: return String(localized: "4:5 縦")
        case .landscape4x3: return String(localized: "4:3 横")
        case .portrait3x4: return String(localized: "3:4 縦")
        }
    }
    /// 幅 / 高さ。original は nil
    var ratio: CGFloat? {
        switch self {
        case .original: return nil
        case .portrait9x16: return 9.0 / 16.0
        case .landscape16x9: return 16.0 / 9.0
        case .square: return 1
        case .portrait4x5: return 4.0 / 5.0
        case .landscape4x3: return 4.0 / 3.0
        case .portrait3x4: return 3.0 / 4.0
        }
    }
}

enum ScalingMode: String, CaseIterable, Identifiable {
    case fit, fitBlur, fill
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .fit: return String(localized: "黒帯")
        case .fitBlur: return String(localized: "ぼかし")
        case .fill: return String(localized: "拡大")
        }
    }
}

enum ResolutionCap: String, CaseIterable, Identifiable {
    case uhd4k, fhd1080, hd720
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .uhd4k: return "4K"
        case .fhd1080: return "1080p"
        case .hd720: return "720p"
        }
    }
    /// 短辺の最大ピクセル数
    var maxShortSide: CGFloat {
        switch self {
        case .uhd4k: return 2160
        case .fhd1080: return 1080
        case .hd720: return 720
        }
    }

    /// cap を超えるなら cap に下げる(プランの最高画質)
    func capped(at cap: ResolutionCap) -> ResolutionCap {
        maxShortSide <= cap.maxShortSide ? self : cap
    }
}

enum ExportQuality: String, CaseIterable, Identifiable {
    case high, standard, small
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .high: return String(localized: "高画質")
        case .standard: return String(localized: "標準")
        case .small: return String(localized: "軽量")
        }
    }
    /// 1080p 相当でのおおよその映像ビットレート(bps)。解像度に比例して換算する
    var videoBitrateAt1080p: Double {
        switch self {
        case .high: return 16_000_000
        case .standard: return 10_000_000
        case .small: return 6_000_000
        }
    }
}

struct CanvasSettings: Equatable {
    var aspect: CanvasAspect = .original
    var scaling: ScalingMode = .fit
    var resolution: ResolutionCap = .uhd4k
    var quality: ExportQuality = .standard
    var frameRate: Int = 30
    /// 書き出しの詳細設定
    var codec: ExportCodec = .auto
    /// nil = quality から自動。手動指定は Mbps
    var bitrateMbps: Double? = nil
    var audioBitrateKbps: Int = 192
    var fileFormat: ExportFileFormat = .mp4
    /// HDR(HLG 10bit)のまま書き出す(素材が HDR のときのみ有効)
    var preserveHDR: Bool = false
    /// 字幕を映像に焼き込む(false なら字幕は映像に入れず SRT 用)
    var burnInSubtitles: Bool = true
}

enum ExportCodec: String, CaseIterable, Identifiable {
    case auto, h264, hevc
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .auto: return String(localized: "自動")
        case .h264: return String(localized: "H.264(互換性重視)")
        case .hevc: return String(localized: "HEVC(高画質・小容量)")
        }
    }
}

enum ExportFileFormat: String, CaseIterable, Identifiable {
    case mp4, mov
    var id: String { rawValue }
    var displayName: String { rawValue.uppercased() }
}

// MARK: - プロジェクト

/// バックグラウンド処理に渡すための値コピー
struct ProjectSnapshot: Equatable {
    var clips: [Clip]
    var subtitles: [SubtitleCue]
    var subtitleStyle: SubtitleStyle
    var audio: AudioSettings
    var canvas: CanvasSettings
    var documentary = DocumentaryStyle()
    var titleCards: [TitleCard] = []
    var lowerThirds: [LowerThird] = []
    /// Bロール・ワイプ・写真などの重ね合わせ(メイン映像の上に描く)
    var overlays: [OverlayClip] = []
    /// ナレーション(録音した音声)のトラック
    var narration: [NarrationClip] = []
    /// 自由配置テキスト・ステッカー
    var textClips: [TextClip] = []
    /// 手書き
    var drawings: [DrawingClip] = []
    /// マーカー(メモ・チャプター・ビート)
    var markers: [TimelineMarker] = []
    var watermark = WatermarkSettings()
    var cover = CoverSettings()
    /// 映像エフェクト(画面全体にかける。VideoEffectModels.swift)
    var videoEffects: [VideoEffectClip] = []
    /// 案件の約束(SponsorCheck.swift)。nil = 案件ではない
    var sponsorBrief: SponsorBrief? = nil
    /// 最後のおまかせ編集の記録(カットした場面の一覧と、戻すための元の作品。AutoEditReport.swift)
    var autoEditReport: AutoEditReport? = nil

    var totalDuration: Double { clips.reduce(0) { $0 + $1.outputDuration } }
    var isEmpty: Bool { clips.isEmpty }
}

@Observable
final class EditorProject {
    var clips: [Clip] = []
    var subtitles: [SubtitleCue] = []
    var subtitleStyle = SubtitleStyle.starter
    var audio = AudioSettings()
    var canvas = CanvasSettings()
    var documentary = DocumentaryStyle()
    var titleCards: [TitleCard] = []
    var lowerThirds: [LowerThird] = []
    /// Bロール・ワイプ・写真などの重ね合わせ(メイン映像の上に描く)
    var overlays: [OverlayClip] = []
    /// ナレーション(録音した音声)のトラック
    var narration: [NarrationClip] = []
    /// 自由配置テキスト・ステッカー
    var textClips: [TextClip] = []
    /// 手書き
    var drawings: [DrawingClip] = []
    /// マーカー(メモ・チャプター・ビート)
    var markers: [TimelineMarker] = []
    var watermark = WatermarkSettings()
    var cover = CoverSettings()
    /// 映像エフェクト(画面全体にかける。VideoEffectModels.swift)
    var videoEffects: [VideoEffectClip] = []
    /// 案件の約束(SponsorCheck.swift)
    var sponsorBrief: SponsorBrief? = nil
    /// 最後のおまかせ編集の記録(AutoEditReport.swift)
    var autoEditReport: AutoEditReport? = nil
    /// restore(_:) で中身を置き換えた回数(元に戻した直後に、開いていたパネルの下書きで上書きしないための印。
    /// 増やすのは restore(_:) だけ。EditorSelection.swift)
    var restoreCount = 0

    var totalDuration: Double { clips.reduce(0) { $0 + $1.outputDuration } }
    var isEmpty: Bool { clips.isEmpty }

    func snapshot() -> ProjectSnapshot {
        ProjectSnapshot(clips: clips, subtitles: subtitles, subtitleStyle: subtitleStyle,
                        audio: audio, canvas: canvas, documentary: documentary,
                        titleCards: titleCards, lowerThirds: lowerThirds, overlays: overlays, narration: narration,
                        textClips: textClips, drawings: drawings, markers: markers, watermark: watermark, cover: cover,
                        videoEffects: videoEffects, sponsorBrief: sponsorBrief, autoEditReport: autoEditReport)
    }

    // MARK: タイムライン計算

    /// 各クリップの出力タイムライン上の開始時刻(トランジションの重なりを反映。CompositionBuilder.timelineLayout と同じ)。
    /// 以前は長さを足すだけで重なりを引いていなかったので、トランジションのたびに後ろのクリップの位置が遅れていた
    func clipStartTimes() -> [Double] {
        let layout = CompositionBuilder.timelineLayout(for: snapshot())
        var result: [Double] = []
        result.reserveCapacity(clips.count)
        var t = 0.0
        for (i, clip) in clips.enumerated() {
            result.append(i < layout.count ? layout[i].start : t)
            t += clip.outputDuration
        }
        return result
    }

    /// 出力タイムライン上の時刻 → (クリップ番号, 元素材上の時刻)
    /// 出力タイムライン上の時刻 → (クリップの番号, 元素材上の時刻)。
    /// トランジションの重なり(CompositionBuilder.timelineLayout)と速度カーブを反映する。
    /// 重なりの中では前のクリップを返す
    func locate(timelineTime: Double) -> (index: Int, sourceTime: Double)? {
        guard !clips.isEmpty else { return nil }
        let layout = CompositionBuilder.timelineLayout(for: snapshot())
        for (i, clip) in clips.enumerated() where i < layout.count {
            let placement = layout[i]
            if timelineTime < placement.end || i == clips.count - 1 {
                let local = max(0, min(timelineTime - placement.start, clip.outputDuration))
                return (i, clip.sourceTime(atOutputOffset: local))
            }
        }
        return nil
    }

    /// 指定したクリップの中での、出力タイムライン上の時刻 → 元素材上の時刻(クリップの外なら nil)
    func sourceTime(timelineTime: Double, inClip clipID: UUID) -> Double? {
        guard let i = index(of: clipID) else { return nil }
        let layout = CompositionBuilder.timelineLayout(for: snapshot())
        guard i < layout.count else { return nil }
        let placement = layout[i]
        guard timelineTime >= placement.start - 0.001, timelineTime <= placement.end + 0.001 else { return nil }
        let clip = clips[i]
        return clip.sourceTime(atOutputOffset: min(max(timelineTime - placement.start, 0), clip.outputDuration))
    }

    // MARK: クリップ操作

    func index(of clipID: UUID) -> Int? {
        clips.firstIndex(where: { $0.id == clipID })
    }

    func clipBinding(id: UUID) -> Binding<Clip>? {
        guard let initial = clips.first(where: { $0.id == id }) else { return nil }
        return Binding(
            get: { [weak self] in self?.clips.first(where: { $0.id == id }) ?? initial },
            set: { [weak self] newValue in
                guard let self, let i = self.index(of: id) else { return }
                self.clips[i] = newValue
            }
        )
    }

    /// クリップを削除し、その区間にあった字幕などの部品も一緒に消して後ろを詰める
    /// (TimelineRipple.swift)。最後のクリップを消したときは部品をすべて消す。
    /// 戻り値は詰めた区間(作品の秒)。再生位置も同じように動かすのに使う
    @discardableResult
    func removeClip(id: UUID) -> (from: Double, to: Double)? {
        guard index(of: id) != nil else { return nil }
        let before = snapshot()
        defer { rememberHidden(in: before) }
        let range = outputRange(ofClip: id)
        let oldTotal = CompositionBuilder.totalDuration(for: snapshot())
        clips.removeAll { $0.id == id }
        if clips.isEmpty {
            clearTimelineItems()
            return nil
        }
        guard let range else { return nil }
        let newTotal = CompositionBuilder.totalDuration(for: snapshot())
        // トランジションの重なりがあるので、実際に短くなった長さを使う
        let removed = max(0, min(oldTotal - newTotal, range.end - range.start))
        removeTimelineRange(from: range.start, to: range.start + removed)
        // 「最後まで」の BGM が始まる所ごと消えたときは、BGM も外す(鳴らないまま残さない)
        removeBGMIfStartsPastEnd()
        return (from: range.start, to: range.start + removed)
    }

    /// 複数のクリップをまとめて削除する(後ろから 1 本ずつ removeClip して詰める)
    func removeClips(ids: Set<UUID>) {
        let ordered: [UUID] = clips.map { $0.id }.filter { ids.contains($0) }
        for id in ordered.reversed() {
            removeClip(id: id)
        }
    }

    /// 選んだクリップを(元の並び順のまま)ひとかたまりに寄せる。かたまりの先頭の位置を返す
    @discardableResult
    func gatherClips(ids: Set<UUID>) -> Range<Int>? {
        guard let first = clips.firstIndex(where: { ids.contains($0.id) }) else { return nil }
        let selected: [Clip] = clips.filter { ids.contains($0.id) }
        let before: [Clip] = clips[..<first].filter { !ids.contains($0.id) }
        let after: [Clip] = clips[first...].filter { !ids.contains($0.id) }
        clips = before + selected + after
        return before.count..<(before.count + selected.count)
    }

    /// 選んだクリップをひとかたまりにして、1 本ぶん前(-1)または後ろ(+1)へ動かす
    @discardableResult
    func moveClips(ids: Set<UUID>, by step: Int) -> Bool {
        guard let block = gatherClips(ids: ids), !block.isEmpty else { return false }
        if step < 0 {
            guard block.lowerBound > 0 else { return false }
            let moved = clips.remove(at: block.lowerBound - 1)
            clips.insert(moved, at: block.upperBound - 1)
        } else {
            guard block.upperBound < clips.count else { return false }
            let moved = clips.remove(at: block.upperBound)
            clips.insert(moved, at: block.lowerBound)
        }
        return true
    }

    func duplicateClip(id: UUID) {
        guard let i = index(of: id) else { return }
        // 後ろの部品(オーバーレイ・字幕・オーディオなど)も、複製したぶん後ろへずらす。
        // 後ろのクリップの頭がトランジションで重なっているときは、重なりの中から始まる後ろのクリップの部品もずらす
        let edge = outputRange(ofClip: id)?.end
        let nextStart: Double? = i + 1 < clips.count ? outputRange(ofClip: clips[i + 1].id)?.start : nil
        let before = layoutDuration
        let original = snapshot()
        let shown = outputRange(ofClip: id)
        clips.insert(clips[i].duplicated(), at: i + 1)
        if let edge {
            insertTimelineGap(at: edge, length: layoutDuration - before, overlapStart: nextStart)
        }
        // 隠した所(モザイク)は、写した映像の同じ所にも付ける(前は複製した方だけ、隠した顔が映っていた)
        let layout = CompositionBuilder.timelineLayout(for: snapshot())
        if let shown, i + 1 < layout.count {
            let copies = MosaicCarry.copies(in: original, from: shown.start, to: shown.end,
                                            shift: layout[i + 1].start - shown.start)
            if !copies.isEmpty {
                textClips.append(contentsOf: copies)
                sortTextClips()
            }
        }
    }

    /// 元素材上の時刻 sourceTime で前後に分割
    @discardableResult
    func splitClip(id: UUID, atSourceTime sourceTime: Double, recording history: EditorHistory? = nil) -> Bool {
        guard let i = index(of: id) else { return false }
        let original = clips[i]
        guard original.splitFailure(atSourceTime: sourceTime) == nil else { return false }
        history?.record(self)
        let layout = captureClipLayout()
        // 分割した切れ目はふつうのカットにする(出ていく側の設定は後ろ、入ってくる側の設定は前にだけ残す)。
        // 前は元のトランジション・J/L カット・フェード・アニメーションが切れ目にも付き、その分だけ後ろがずれていた
        var first = original
        first.restrictToSource(original.startTime, sourceTime, of: original)
        first.clearCutEdges(head: false, tail: true)
        var second = original.duplicated()
        second.restrictToSource(sourceTime, original.endTime, of: original)
        second.clearCutEdges(head: true, tail: false)
        clips[i] = first
        clips.insert(second, at: i + 1)
        // 後ろのクリップとの重なりが短くなった分などを、字幕・テキストなどにも合わせる
        rippleTimelineItems(from: layout)
        return true
    }

    // MARK: 字幕操作

    @discardableResult
    func addSubtitle(at time: Double, duration: Double = 3, text: String = String(localized: "テキストを入力")) -> SubtitleCue {
        let start = max(0, time)
        let cue = SubtitleCue(start: start, end: start + duration, text: text)
        subtitles.append(cue)
        sortSubtitles()
        return cue
    }

    func sortSubtitles() {
        subtitles.sort { $0.start < $1.start }
    }

    func removeSubtitle(id: UUID) {
        subtitles.removeAll { $0.id == id }
    }

    func subtitleBinding(id: UUID) -> Binding<SubtitleCue>? {
        guard let initial = subtitles.first(where: { $0.id == id }) else { return nil }
        return Binding(
            get: { [weak self] in self?.subtitles.first(where: { $0.id == id }) ?? initial },
            set: { [weak self] newValue in
                guard let self, let i = self.subtitles.firstIndex(where: { $0.id == id }) else { return }
                self.subtitles[i] = newValue
            }
        )
    }
}

// MARK: - 重ね合わせの操作

extension EditorProject {
    func overlayBinding(id: UUID) -> Binding<OverlayClip>? {
        guard let initial = overlays.first(where: { $0.id == id }) else { return nil }
        return Binding(
            get: { [weak self] in self?.overlays.first(where: { $0.id == id }) ?? initial },
            set: { [weak self] newValue in
                guard let self, let i = self.overlays.firstIndex(where: { $0.id == id }) else { return }
                self.overlays[i] = newValue
            }
        )
    }

    func removeOverlay(id: UUID) {
        overlays.removeAll { $0.id == id }
    }

    func sortOverlays() {
        overlays.sort { $0.start < $1.start }
    }
}

// MARK: - ナレーションの操作

extension EditorProject {
    func narrationBinding(id: UUID) -> Binding<NarrationClip>? {
        guard let initial = narration.first(where: { $0.id == id }) else { return nil }
        return Binding(
            get: { [weak self] in self?.narration.first(where: { $0.id == id }) ?? initial },
            set: { [weak self] newValue in
                guard let self, let i = self.narration.firstIndex(where: { $0.id == id }) else { return }
                self.narration[i] = newValue
            }
        )
    }

    func removeNarration(id: UUID) {
        narration.removeAll { $0.id == id }
    }

    func sortNarration() {
        narration.sort { $0.start < $1.start }
    }
}

// MARK: - テキスト・手書き・マーカーの操作

extension EditorProject {
    func textClipBinding(id: UUID) -> Binding<TextClip>? {
        guard let initial = textClips.first(where: { $0.id == id }) else { return nil }
        return Binding(
            get: { [weak self] in self?.textClips.first(where: { $0.id == id }) ?? initial },
            set: { [weak self] newValue in
                guard let self, let i = self.textClips.firstIndex(where: { $0.id == id }) else { return }
                self.textClips[i] = newValue
            }
        )
    }
    func removeTextClip(id: UUID) { textClips.removeAll { $0.id == id } }
    func sortTextClips() { textClips.sort { $0.start < $1.start } }

    func drawingBinding(id: UUID) -> Binding<DrawingClip>? {
        guard let initial = drawings.first(where: { $0.id == id }) else { return nil }
        return Binding(
            get: { [weak self] in self?.drawings.first(where: { $0.id == id }) ?? initial },
            set: { [weak self] newValue in
                guard let self, let i = self.drawings.firstIndex(where: { $0.id == id }) else { return }
                self.drawings[i] = newValue
            }
        )
    }
    func removeDrawing(id: UUID) { drawings.removeAll { $0.id == id } }

    func markerBinding(id: UUID) -> Binding<TimelineMarker>? {
        guard let initial = markers.first(where: { $0.id == id }) else { return nil }
        return Binding(
            get: { [weak self] in self?.markers.first(where: { $0.id == id }) ?? initial },
            set: { [weak self] newValue in
                guard let self, let i = self.markers.firstIndex(where: { $0.id == id }) else { return }
                self.markers[i] = newValue
            }
        )
    }
    func removeMarker(id: UUID) { markers.removeAll { $0.id == id } }
    func sortMarkers() { markers.sort { $0.time < $1.time } }

    /// チャプター一覧のテキスト(YouTube の概要欄用)。先頭に 0:00 が無ければ補う
    func chapterListText() -> String {
        let chapters = markers.filter { $0.kind == .chapter }.sorted { $0.time < $1.time }
        var lines: [String] = []
        if chapters.first.map({ $0.time > 0.5 }) ?? true { lines.append(String(localized: "0:00 はじめに")) }
        for c in chapters {
            let t = Int(c.time.rounded(.down))
            let h = t / 3600, m = (t % 3600) / 60, s = t % 60
            let stamp = h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
            lines.append(String(localized: "\(stamp) \(c.name.isEmpty ? String(localized: "チャプター") : c.name)"))
        }
        return lines.joined(separator: "\n")
    }

    /// 出力タイムライン上の時刻 → そのクリップの出力上の開始時刻(トランジション重なりは考慮しない)
    func clipTimelineStart(id: UUID) -> Double? {
        guard let i = index(of: id) else { return nil }
        return clipStartTimes()[i]
    }
}

extension SpeedCurve {
    /// 再生(CompositionBuilder.speedPlan)と時刻の変換(Clip.outputOffset / sourceTime)で共通に使う等速区間。
    /// カーブの点を必ず区間の境目にし、点と点の間は速さの比が 1.2 倍を超えないように分ける(速さの比が一定になる位置で切る)。
    /// 各区間の速さは「区間の長さ ÷ ∫1/v」(直線で変わる速さなので対数平均)。
    /// 前は 24 等分した区間の真ん中の速さを使っていたので、「一瞬だけ止まる」の 0.2x の谷が消えて全体が速送りになり、
    /// マーカー・字幕の位置(256 区間で計算)とも合っていなかった。
    /// trimmed はトリミング後の長さ(元素材の秒)。1 区間が元素材で 1/60 秒より短くならないようにする
    func playbackSegments(trimmed: Double) -> [(fromPosition: Double, toPosition: Double, speed: Double)] {
        guard enabled, points.count >= 2 else { return [(fromPosition: 0, toPosition: 1, speed: 1)] }
        // 区間の境目(点の位置。0 と 1 を必ず含め、同じ位置の点は 1 つにする)
        var stops: [Double] = [0]
        for point in points {
            let p = min(max(point.position, 0), 1)
            if p > stops[stops.count - 1] + 1e-6 { stops.append(p) }
        }
        if stops[stops.count - 1] < 1 - 1e-6 {
            stops.append(1)
        } else {
            stops[stops.count - 1] = 1
        }
        let minPiece: Double = trimmed > 0 ? (1.0 / 60.0) / trimmed : 1
        var result: [(fromPosition: Double, toPosition: Double, speed: Double)] = []
        for i in 1..<stops.count {
            let a = stops[i - 1]
            let b = stops[i]
            // 点の上は前後どちらの直線かあいまいなので、少し内側の速さを使う
            let inset = (b - a) * 1e-6
            let va = speed(at: a + inset)
            let vb = speed(at: b - inset)
            let ratio = max(va, vb) / max(min(va, vb), 0.05)
            var count = ratio > 1.0001 ? Int((log(ratio) / log(1.2)).rounded(.up)) : 1
            count = max(1, min(count, 32, Int((b - a) / minPiece)))
            var x0 = a
            var v0 = va
            for k in 1...count {
                let x1: Double
                let v1: Double
                if k == count || abs(vb - va) < 1e-9 {
                    x1 = b
                    v1 = vb
                } else {
                    v1 = va * pow(vb / va, Double(k) / Double(count))
                    x1 = a + (v1 - va) / (vb - va) * (b - a)
                }
                let mean = abs(v1 - v0) < 1e-9 ? v0 : (v1 - v0) / log(v1 / v0)
                result.append((fromPosition: x0, toPosition: x1, speed: max(mean, 0.05)))
                x0 = x1
                v0 = v1
                if x1 >= b { break }
            }
        }
        return result
    }
}

extension Clip {
    /// 速度カーブを付けたクリップの区間ごとの(元素材の長さ, 出力の長さ)。CompositionBuilder.speedPlan と同じ区間で、
    /// 合計が outputDuration になるよう比例配分する(実際の再生と、マーカー・字幕・キーフレームなどの位置を一致させる)
    private func speedCurvePieces() -> [(source: Double, output: Double)] {
        let trimmed = trimmedDuration
        let segments = speedCurve.playbackSegments(trimmed: trimmed)
        var pieces: [(source: Double, output: Double)] = []
        pieces.reserveCapacity(segments.count)
        var total = 0.0
        for segment in segments {
            let source = (segment.toPosition - segment.fromPosition) * trimmed
            let output = source / max(segment.speed, 0.05)
            pieces.append((source: source, output: output))
            total += output
        }
        let target = outputDuration
        guard total > 0, total.isFinite, target > 0 else { return pieces }
        let factor = target / total
        for i in pieces.indices {
            pieces[i].output *= factor
        }
        return pieces
    }

    /// クリップ先頭からの出力秒 → 元素材上の時刻(速度・速度カーブを考慮。outputOffset(atSourceTime:) の逆)
    func sourceTime(atOutputOffset offset: Double) -> Double {
        preparedSourceTime(atOutputOffset: offset, pieces: nil)
    }

    private func preparedSourceTime(
        atOutputOffset offset: Double,
        pieces: [(source: Double, output: Double)]?
    ) -> Double {
        let trimmed = trimmedDuration
        guard trimmed > 0 else { return startTime }
        if speedCurve.enabled {
            var source = 0.0
            var total = 0.0
            for piece in pieces ?? speedCurvePieces() {
                if total + piece.output >= offset {
                    let fraction = piece.output > 0 ? (offset - total) / piece.output : 0
                    return startTime + source + min(max(fraction, 0), 1) * piece.source
                }
                total += piece.output
                source += piece.source
            }
            return endTime
        }
        return startTime + min(max(offset, 0), outputDuration) * speed
    }

    /// 元素材上の時刻 → クリップ先頭からの出力秒(sourceTime(atOutputOffset:) の逆。速度・速度カーブを考慮。
    /// ClipFXTimeline.outputOffset もこれを使う)
    func outputOffset(atSourceTime source: Double) -> Double {
        preparedOutputOffset(atSourceTime: source, pieces: nil)
    }

    /// ひとつの表示に必要な変換情報。
    /// View の外に保存せず、クリップが変更されたら作り直す。
    struct PreparedPlayback {
        private let clip: Clip
        private let pieces: [(source: Double, output: Double)]?
        private let sortedKeys: [Keyframe]
        let duration: Double
        let startTime: Double
        let endTime: Double

        init(_ clip: Clip) {
            self.clip = clip
            self.pieces = clip.speedCurve.enabled ? clip.speedCurvePieces() : nil
            self.sortedKeys = clip.keyframes.sorted { $0.time < $1.time }
            self.duration = max(0, clip.outputDuration)
            self.startTime = clip.startTime
            self.endTime = clip.endTime
        }

        var hasKeys: Bool { !sortedKeys.isEmpty }

        func sourceTime(atOutputOffset offset: Double) -> Double {
            clip.preparedSourceTime(atOutputOffset: offset, pieces: pieces)
        }

        func outputOffset(atSourceTime source: Double) -> Double {
            clip.preparedOutputOffset(atSourceTime: source, pieces: pieces)
        }

        func clampedOffset(timelineTime: Double, start: Double) -> Double {
            min(max(timelineTime - start, 0), duration)
        }

        func clampedSource(timelineTime: Double, start: Double) -> Double {
            let offset = clampedOffset(timelineTime: timelineTime, start: start)
            return min(max(sourceTime(atOutputOffset: offset), startTime), endTime)
        }

        /// EditorProject.sourceTime(timelineTime:inClip:) と同じ境界判定。
        /// トランジション中も対象のクリップ自身の開始時刻を使う。
        func sourceIfVisible(timelineTime: Double,
            range: ClosedRange<Double>?) -> Double? {
            guard let range,
            timelineTime >= range.lowerBound - 0.001,
            timelineTime <= range.upperBound + 0.001 else {
                return nil
            }
            let offset = clampedOffset(timelineTime: timelineTime,
                start: range.lowerBound)
            return sourceTime(atOutputOffset: offset)
        }

        func keyframeValue(atSourceTime source: Double) -> KeyframeInterpolator.Value {
            KeyframeInterpolator.valueFromSorted(
                at: source,
                keyframes: sortedKeys,
                fallback: ClipKeyframeTrack.identity
            )
        }
    }

    private func preparedOutputOffset(
        atSourceTime source: Double,
        pieces: [(source: Double, output: Double)]?
    ) -> Double {
        let trimmed = trimmedDuration
        guard trimmed > 0 else { return 0 }
        let local = min(max(source - startTime, 0), trimmed)
        if speedCurve.enabled {
            var start = 0.0
            var total = 0.0
            for piece in pieces ?? speedCurvePieces() {
                if local <= start + piece.source {
                    let fraction = piece.source > 0 ? (local - start) / piece.source : 0
                    return total + min(max(fraction, 0), 1) * piece.output
                }
                start += piece.source
                total += piece.output
            }
            return total
        }
        return local / max(speed, 0.01)
    }

    /// 被写体フラッシュの時刻(クリップの出力上の先頭からの秒)を、old で光っていたのと同じ元素材のコマで光るように直す
    /// (頭のトリミング・速度・タイムリマップ・スリップを変えたとき。TimelineRipple の rippleTimelineItems とスリップから呼ぶ)。
    /// 既定の「クリップの始まり」(0)は先頭のまま。そのコマが頭で切られたら新しい先頭で光らせ、終わりで切られたら光らせない
    /// (分割の restrictToSource と同じ扱い)。変えたら true
    @discardableResult
    mutating func keepSubjectFlashSource(from old: Clip) -> Bool {
        guard subjectFlash.enabled, old.subjectFlash.enabled, old.subjectFlash.time > 0.0005 else { return false }
        // old の画面に出ていた元素材の秒(逆再生は鏡像)
        var shown = old.sourceTime(atOutputOffset: old.subjectFlash.time)
        if old.isReversed && old.reversedURL != nil {
            shown = old.startTime + old.endTime - shown
        }
        // 新しいクリップの再生順の位置(逆再生は鏡像)
        let position = (isReversed && reversedURL != nil) ? startTime + endTime - shown : shown
        if position > endTime + 0.0005 {
            subjectFlash.enabled = false
            subjectFlash.time = 0
            return true
        }
        let time = max(0, outputOffset(atSourceTime: position))
        guard abs(time - subjectFlash.time) > 0.0005 else { return false }
        subjectFlash.time = time
        return true
    }
}
