import Foundation
import CoreGraphics

// =====================================================================
// ドキュメンタリー風の演出(共通の契約)。
// 時刻はすべて出力タイムライン上の秒。
// =====================================================================

/// 全体の色味
enum LookPreset: String, CaseIterable, Identifiable {
    case none
    /// 彩度控えめ、やや青緑の影と暖かい肌色(ドキュメンタリーの定番)
    case documentary
    /// 暖かく柔らかい映画調
    case cinematicWarm
    /// 高コントラストのモノクロ
    case noir
    /// 色あせたフィルム調
    case vintage

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .none: return String(localized: "なし")
        case .documentary: return String(localized: "ドキュメンタリー")
        case .cinematicWarm: return String(localized: "シネマ(暖色)")
        case .noir: return String(localized: "モノクロ")
        case .vintage: return String(localized: "フィルム")
        }
    }
}

/// 作品全体にかかる演出
struct DocumentaryStyle: Equatable {
    /// 既定ではすべてオフ(ユーザー設定: 新規作成時は何もかけない)
    var look: LookPreset = .none
    /// 色味の強さ 0...1
    var lookIntensity: Double = 0.85
    /// 2.39:1 の上下黒帯
    var letterbox: Bool = false
    /// フィルム粒子 0...1
    var filmGrain: Double = 0
    /// 周辺減光 0...1
    var vignette: Double = 0
    /// 冒頭を黒からフェードイン、最後を黒へフェードアウト(各 1.5 秒)
    var fadeFromToBlack: Bool = false
    /// クリップのつなぎ目を一瞬黒に落とす(0.5 秒)
    var dipToBlackBetweenClips: Bool = false
    /// 字幕(=話している区間)の間だけ BGM を下げる
    var autoDucking: Bool = false
    /// ダッキング時の BGM 音量の倍率 0...1
    var duckingLevel: Float = 0.3

    var isActive: Bool {
        look != .none || letterbox || filmGrain > 0 || vignette > 0 || fadeFromToBlack || dipToBlackBetweenClips
    }
}

/// 章タイトル(黒い画面に白い文字)
struct TitleCard: Identifiable, Equatable {
    var id = UUID()
    var start: Double
    var duration: Double = 3
    /// 例: 「第1章」
    var heading: String
    /// 例: 「はじまり」
    var title: String
    /// true なら黒背景で映像を隠す。false なら映像の上に文字だけ重ねる
    var opaqueBackground: Bool = true

    var end: Double { start + duration }
}

/// 画面下部などに出すテロップ
enum CaptionKind: String, CaseIterable, Identifiable {
    /// 人物の名前と肩書き(左下)
    case nameplate
    /// 場所と日付(左上)
    case location
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .nameplate: return String(localized: "名前と肩書き")
        case .location: return String(localized: "場所・日付")
        }
    }
}

struct LowerThird: Identifiable, Equatable {
    var id = UUID()
    var kind: CaptionKind = .nameplate
    var start: Double
    var duration: Double = 4
    /// ネームプレート: 名前 / 場所: 地名
    var primary: String
    /// ネームプレート: 肩書き / 場所: 日付など
    var secondary: String = ""
    /// 基本の場所(名前は左下・場所は左上)から指で動かした分。映像の幅・高さに対する割合で、右・下が正
    /// (DocumentaryRenderer.placedLowerThird。プレビューのドラッグで入る)
    var offsetX: Double = 0
    var offsetY: Double = 0
    /// 見た目・帯の色・大きさ(後から足した。既定はこれまでと同じ見た目)
    var look: TelopLook = .line
    var barColor: TelopBarColor = .blue
    var size: TelopSize = .standard

    var end: Double { start + duration }
    /// 指で動かしてあるか(動かしたものは、同じ時間に出るほかのテロップと重ねて並べない)
    var isMoved: Bool { offsetX != 0 || offsetY != 0 }
}

/// 名前テロップの見た目
enum TelopLook: String, CaseIterable, Identifiable {
    /// 細い線と白い文字(これまでの見た目)
    case line
    /// 色の帯に白い文字
    case bar
    /// 名前は色の帯、肩書きは黒い帯(場所・日付は色の帯と同じ)
    case twoTone
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .line: return String(localized: "標準")
        case .bar: return String(localized: "色の帯")
        case .twoTone: return String(localized: "2 段の帯")
        }
    }
}

/// 名前テロップの帯の色
enum TelopBarColor: String, CaseIterable, Identifiable {
    case blue, red, green, orange, purple, black
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .blue: return String(localized: "青")
        case .red: return String(localized: "赤")
        case .green: return String(localized: "緑")
        case .orange: return String(localized: "オレンジ")
        case .purple: return String(localized: "紫")
        case .black: return String(localized: "黒")
        }
    }
    /// 0...1 の赤・緑・青(白い文字が読める濃さ)
    var rgb: (r: Double, g: Double, b: Double) {
        switch self {
        case .blue: return (r: 0.10, g: 0.36, b: 0.80)
        case .red: return (r: 0.80, g: 0.14, b: 0.16)
        case .green: return (r: 0.07, g: 0.50, b: 0.27)
        case .orange: return (r: 0.86, g: 0.42, b: 0.04)
        case .purple: return (r: 0.44, g: 0.22, b: 0.72)
        case .black: return (r: 0.06, g: 0.06, b: 0.06)
        }
    }
}

/// 名前テロップの大きさ
enum TelopSize: String, CaseIterable, Identifiable {
    case small, standard, large
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .small: return String(localized: "小")
        case .standard: return String(localized: "標準")
        case .large: return String(localized: "大")
        }
    }
    /// 文字の大きさの倍率
    var scale: Double {
        switch self {
        case .small: return 0.8
        case .standard: return 1
        case .large: return 1.35
        }
    }
}
