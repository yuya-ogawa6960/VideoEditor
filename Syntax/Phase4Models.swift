import Foundation
import CoreGraphics

// =====================================================================
// 第4弾の共通データ定義(契約)。
// マスク、自動リフレーム、手ぶれ補正、画質補正、3D ズーム、ワンタップ編集、AI 台本。
// 解析結果(リフレーム・手ぶれ)は「元素材上の秒」でサンプリングして保持する。
// =====================================================================

// MARK: - マスク

enum MaskShape: String, CaseIterable, Identifiable {
    case none, circle, rectangle, linear, mirror, roundedRectangle, star, heart
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .none: return String(localized: "なし")
        case .circle: return String(localized: "円")
        case .rectangle: return String(localized: "四角")
        case .linear: return String(localized: "直線(片側)")
        case .mirror: return String(localized: "帯(両側)")
        case .roundedRectangle: return String(localized: "角丸四角")
        case .star: return String(localized: "星")
        case .heart: return String(localized: "ハート")
        }
    }
}

struct MaskSettings: Equatable {
    var shape: MaskShape = .none
    var center: NormalizedPoint = .center
    /// 画面の短辺に対する幅・高さの比率
    var width: Double = 0.6
    var height: Double = 0.6
    /// 度
    var rotation: Double = 0
    /// ぼかし幅(短辺比率 0 ... 0.3)
    var feather: Double = 0.05
    var inverted: Bool = false
    /// 角丸四角の半径(短辺比率)
    var cornerRadius: Double = 0.08
    var isActive: Bool { shape != .none }
}

// MARK: - 自動リフレーム(人物追尾)

struct ReframeSample: Equatable {
    /// 元素材上の秒
    var time: Double
    /// 注目点(0...1、左上原点)
    var center: NormalizedPoint
    /// 検出の確からしさ 0...1
    var confidence: Double
}

struct ReframeTrack: Equatable {
    var enabled: Bool = false
    /// time 昇順
    var samples: [ReframeSample] = []
    /// なめらかさ 0...1(大きいほどゆっくり追う)
    var smoothing: Double = 0.7
    /// 被写体をどれだけ大きく映すか 1 ... 2
    var zoom: Double = 1
    var isActive: Bool { enabled && samples.count >= 2 }

    /// 元素材上の時刻での注目点(線形補間)。サンプルが無ければ中央
    func center(at time: Double) -> NormalizedPoint {
        guard let first = samples.first else { return .center }
        if time <= first.time { return first.center }
        for i in 1..<samples.count {
            let a = samples[i - 1], b = samples[i]
            if time <= b.time {
                let span = max(b.time - a.time, 1e-6)
                let u = (time - a.time) / span
                return NormalizedPoint(x: a.center.x + (b.center.x - a.center.x) * u, y: a.center.y + (b.center.y - a.center.y) * u)
            }
        }
        return samples.last!.center
    }
}

// MARK: - 手ぶれ補正

struct StabilizationSample: Equatable {
    /// 元素材上の秒
    var time: Double
    /// このフレームに加える補正(画面幅・高さに対する比率、度)
    var dx: Double
    var dy: Double
    var rotation: Double
}

struct StabilizationTrack: Equatable {
    var enabled: Bool = false
    var samples: [StabilizationSample] = []
    /// 補正の強さ 0...1
    var strength: Double = 0.8
    /// 端の黒を隠すための拡大 1.0 ... 1.3
    var cropZoom: Double = 1.1
    var isActive: Bool { enabled && samples.count >= 2 }

    func sample(at time: Double) -> StabilizationSample? {
        guard let first = samples.first else { return nil }
        if time <= first.time { return first }
        for i in 1..<samples.count {
            let a = samples[i - 1], b = samples[i]
            if time <= b.time {
                let span = max(b.time - a.time, 1e-6)
                let u = (time - a.time) / span
                return StabilizationSample(time: time, dx: a.dx + (b.dx - a.dx) * u, dy: a.dy + (b.dy - a.dy) * u, rotation: a.rotation + (b.rotation - a.rotation) * u)
            }
        }
        return samples.last
    }
}

// MARK: - 画質補正

struct ClipEnhancements: Equatable {
    /// 映像のノイズ除去 0...1
    var denoise: Double = 0
    /// 美肌(顔のなめらかさ) 0...1
    var retouch: Double = 0
    /// 簡易高画質化(輪郭強調つき拡大) 0...1
    var sharpenUpscale: Double = 0
    var isIdentity: Bool { denoise == 0 && retouch == 0 && sharpenUpscale == 0 }
}

// MARK: - 3D ズーム(写真の奥行き)

struct DepthParallax: Equatable {
    var enabled: Bool = false
    /// 視差の強さ 0...1
    var strength: Double = 0.5
    /// 動きの向き
    var direction: ParallaxDirection = .zoomIn
}

enum ParallaxDirection: String, CaseIterable, Identifiable {
    case zoomIn, zoomOut, panLeft, panRight
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .zoomIn: return String(localized: "ズームイン")
        case .zoomOut: return String(localized: "ズームアウト")
        case .panLeft: return String(localized: "左へ")
        case .panRight: return String(localized: "右へ")
        }
    }
}

// MARK: - ワンタップ編集・テンプレート

enum AutoEditStyle: String, CaseIterable, Identifiable, Codable {
    case documentary, vlog, short, family, howto
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .documentary: return String(localized: "ドキュメンタリー")
        case .vlog: return String(localized: "Vlog・旅行")
        case .short: return String(localized: "ショート")
        case .family: return String(localized: "家族の記録")
        case .howto: return String(localized: "解説・紹介")
        }
    }
}

/// 画面・オーダー・テンプレートからその場で作る。おまかせ編集の記録(AutoEditReport.Recipe)にだけ、直しのために残す
/// (項目を足すときは、無くてもよいもの(Optional)にする。そうしないと、前の版の記録が読めなくなる)
struct AutoEditSettings: Equatable, Codable {
    /// planHints は作るたびに決めるので残さない
    private enum CodingKeys: String, CodingKey {
        case style, targetDuration, useBGMBeats, addTitleCard, titleText, addTransitions, applyLook, preferFaces, preferSpeech
        case cutNonSpeech, cutRetakes, cutLookups, styleIsExplicit, pace, wantsMusic, automaticLength, most, storyOrder
    }


    var style: AutoEditStyle = .documentary
    /// 目標の長さ(秒)。0 = 全部使う
    var targetDuration: Double = 60 {
        didSet {
            // 前に言われた上限より長くしてほしい(または全部使う)ときは、上限を忘れる(計算の端数では忘れない)
            if let limit = most, targetDuration <= 0 || targetDuration > limit + 0.05 { most = nil }
        }
    }
    /// 「1分以内に」と頼まれた、できあがりが超えてはいけない長さ(秒)。このあとの直しでも守る
    private(set) var most: Double? = nil
    var useBGMBeats: Bool = true
    /// 最初にタイトルを入れる(ふだんはオフ)
    var addTitleCard: Bool = false
    var titleText: String = ""
    var addTransitions: Bool = true
    var applyLook: Bool = true
    var preferFaces: Bool = true
    var preferSpeech: Bool = true
    /// 話していない所(声の無い区間・言いよどみ)を詰める(TalkCleanup.swift)
    var cutNonSpeech: Bool = true
    /// 言い直しは最後の回だけ残す
    var cutRetakes: Bool = true
    /// 調べ物の場面(声の無い 2 秒以上)を切る。当たりはずれがあるのでふだんはオフ
    var cutLookups: Bool = false
    /// style を人(画面のカード・オーダー・テンプレート)が選んだか。false なら作る前に素材から決める
    /// (AutoEditor.inferStyle。縦 → ショート、話が多い → 解説、話が少ない → Vlog)。
    /// 黒帯(レターボックス)は、ドキュメンタリーをはっきり選んだときだけ付ける
    var styleIsExplicit: Bool = true
    /// カットのテンポ(1 カットの長さとトランジションの多さ)
    var pace: AutoEditPace = .normal
    /// BGM。nil = 指定なし(曲が無ければ用意された曲から選ぶ)、true = つけてほしい、false = いらない
    var wantsMusic: Bool? = nil
    /// 長さをおまかせにするか(targetDuration には素材から決めた目安を入れておく。AI カットでは AI が決める)
    var automaticLength: Bool = false
    /// 並べ方(撮った順 / いちばんの見どころから始める / おまかせ)
    var storyOrder: AutoEditStoryOrder = .auto
    /// 外から渡す編集の方針(あとで AI の「編集プラン」が入れる)。nil なら使わない
    var planHints: AutoEditPlanHints? = nil

    /// 長さを「おまかせ」にしたときの目安(秒)。縦の動画は 15〜60 秒、横の動画は 30 秒〜10 分
    static func automaticTarget(footage: Double, vertical: Bool) -> Double {
        let wanted = vertical ? min(max(footage * 0.4, 15), 60) : min(max(footage * 0.35, 30), 600)
        // 素材より長い目安は出さない
        return min((wanted / 5).rounded() * 5, max(footage, 5))
    }

    /// クリップ 1 つのときの目安。作品全体の目安のままだと、短いクリップはどこも切らずに終わる
    static func clipTarget(footage: Double, vertical: Bool) -> Double {
        min(automaticTarget(footage: footage, vertical: vertical), max(2, (footage * 0.7).rounded()))
    }

    /// 人が変えた項目(previous と current で違うもの)だけを入れた設定
    func takingChanges(from previous: AutoEditSettings, to current: AutoEditSettings) -> AutoEditSettings {
        var result = self

        func take<T: Equatable>(_ path: WritableKeyPath<AutoEditSettings, T>) {
            if previous[keyPath: path] != current[keyPath: path] { result[keyPath: path] = current[keyPath: path] }
        }

        take(\.style)
        take(\.styleIsExplicit)
        take(\.useBGMBeats)
        take(\.addTitleCard)
        take(\.titleText)
        take(\.addTransitions)
        take(\.applyLook)
        take(\.preferFaces)
        take(\.preferSpeech)
        take(\.cutNonSpeech)
        take(\.cutRetakes)
        take(\.cutLookups)
        take(\.pace)
        take(\.wantsMusic)
        take(\.storyOrder)
        if previous.withLength(of: current) != previous { result = result.withLength(of: current) }
        return result
    }

    /// 長さの決め方(秒・おまかせか・上限)だけを、other と同じにした設定
    func withLength(of other: AutoEditSettings) -> AutoEditSettings {
        var result = self
        result.targetDuration = other.targetDuration
        result.automaticLength = other.automaticLength
        result.most = other.most
        return result
    }

    /// ちょうどの長さを頼まれているか(おまかせの長さと、「1分以内で」のような上限だけのときは、短めでもよい)
    var asksExactLength: Bool {
        !automaticLength && targetDuration > 0 && targetDuration < (most ?? .infinity) - 0.04
    }

    /// できあがりを、seconds 秒より長くしない
    mutating func limit(to seconds: Double?) {
        if let seconds, targetDuration > seconds { targetDuration = seconds }
        most = seconds
    }
}

/// おまかせ編集のテンポ
enum AutoEditPace: String, CaseIterable, Identifiable, Equatable, Codable {
    case slow, normal, fast
    var id: String { rawValue }
}

/// おまかせ編集の並べ方
enum AutoEditStoryOrder: String, CaseIterable, Identifiable, Equatable, Codable {
    /// ショートはいちばんの見どころから、それ以外は撮った順。最後は落ち着いた場面で終える
    case auto
    /// 撮った順(クリップの順・素材の時刻の順)のまま
    case chronological
    /// いちばんの見どころから始めて、あとは撮った順
    case hookFirst
    var id: String { rawValue }
}

/// 外から渡す編集の方針(AI の「編集プラン」用の差し込み口)。AutoEditor.plan が区間を選んだあとの並べ方と、
/// 選ぶ区間の優先に使う。空の項目は使わない
struct AutoEditPlanHints: Equatable {
    /// 必ず使いたい区間(この順に並べる)。clipID のクリップの元素材上の秒
    var shots: [AutoEditShotHint] = []
    /// クリップの並べたい順(クリップの id)。ここに無いクリップは後ろに元の順で並べる
    var clipOrder: [UUID] = []
    /// 最初に見せたいクリップ(その中でいちばん良い区間を先頭に置く)
    var openingClipID: UUID? = nil
    /// 最後に見せたいクリップ(その中の区間を最後に置く)
    var endingClipID: UUID? = nil
    /// 使わないクリップ
    var excludedClipIDs: [UUID] = []
    /// 曲の雰囲気(BGMMood の rawValue)。曲を選ぶときにいちばん優先する
    var musicMood: String? = nil
    /// 1 カットの目安の長さ(秒)。nil ならスタイルとテンポで決める
    var shotSeconds: Double? = nil
    /// shots だけを使う(AI カット。ほかの見どころで埋めない・頼まれた長さに合わせて詰めたり延ばしたりしない)。
    /// 話の途中で切らない・揺れている所で切らない、の手直しだけはする
    var exclusiveShots: Bool = false
    /// 必ず残す場面(人が選んだ所・案件で言う約束の言葉がある所)。並び順は決めず、どのカットの決め方でも、
    /// 長さを超えても、この区間は全部残す(AutoEditor.enforceKeeps)
    var keeps: [AutoEditShotHint] = []
    /// 曲を付けたときに、話していない切れ端の音をどれだけ残すか(元の音量に掛ける)。nil ならスタイルで決める
    var ambientLevel: Float? = nil
    /// 優先して選ぶ、映っているもの(HighlightAnalyzer の点数に足す)
    var subject: AutoEditSubject? = nil
    /// 板に乗って滑る動画として、技の始まりから終わりまでを探して並べる(BoardFootage・SkatePlan)。見つからなければ、ふつうに選ぶ
    var board: BoardSport? = nil
    /// 先に選ぶ曲(BGMTrack の id)
    var songs: [String] = []

    init(shots: [AutoEditShotHint] = [], clipOrder: [UUID] = [], openingClipID: UUID? = nil,
         endingClipID: UUID? = nil, excludedClipIDs: [UUID] = [], musicMood: String? = nil,
         shotSeconds: Double? = nil, exclusiveShots: Bool = false, keeps: [AutoEditShotHint] = [],
         ambientLevel: Float? = nil, subject: AutoEditSubject? = nil) {
        self.keeps = keeps
        self.ambientLevel = ambientLevel
        self.subject = subject
        self.shots = shots
        self.clipOrder = clipOrder
        self.openingClipID = openingClipID
        self.endingClipID = endingClipID
        self.excludedClipIDs = excludedClipIDs
        self.musicMood = musicMood
        self.shotSeconds = shotSeconds
        self.exclusiveShots = exclusiveShots
    }
}

/// 使いたい区間 1 つ(元素材上の秒)
struct AutoEditShotHint: Equatable, Codable {
    var clipID: UUID
    var start: Double
    var end: Double

    init(clipID: UUID, start: Double, end: Double) {
        self.clipID = clipID
        self.start = start
        self.end = end
    }
}

/// 自動ハイライトの候補
struct HighlightSegment: Identifiable, Equatable {
    var id = UUID()
    var clipID: UUID
    /// 元素材上の秒
    var start: Double
    var end: Double
    /// 0...1
    var score: Double
    var reason: String
}

// MARK: - AI 台本

enum ScriptTone: String, CaseIterable, Identifiable {
    case calm, friendly, energetic, formal
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .calm: return String(localized: "落ち着いた")
        case .friendly: return String(localized: "親しみやすい")
        case .energetic: return String(localized: "元気")
        case .formal: return String(localized: "丁寧")
        }
    }
}

struct ScriptLine: Identifiable, Equatable {
    var id = UUID()
    /// 出力タイムライン上の秒(目安)
    var time: Double
    var text: String
}
