import SwiftUI
import UIKit

// =====================================================================
// アプリの見た目(着せかえ)。設定の「アプリの見た目」で選ぶ。
// - 標準: 夜のコーラル(2026-12 のデザイン。何も選んでいない人はこれ)
// - かっこいい: 黒と青のガラス。角を斜めに落としたボタン
// - かわいい: うすいピンクの明るい画面。丸い文字と丸いボタン
// 変わるのはアプリの操作画面だけ。動画の中の字幕・テロップ・書き出し結果は変わらない。
//
// 画面を書くときは、これまでどおり VM(DesignTokens.swift)の色・文字・角丸を使う。選んでいる見た目のものが返る。
// VM の値を body の中で読めば、見た目を変えたときにその画面も描き直される(AppSkinStore が @Observable なので)。
// 色を static let や init で取っておくと変わらなくなるので、使うときに読む。
// 映像の上や黒い画面の中身には .vmOnVideo() を付ける(明るい見た目でも、文字が白のまま読める)。
// =====================================================================

enum AppSkin: String, CaseIterable, Identifiable, Sendable {
    case standard, cool, cute

    var id: String { rawValue }

    var name: String {
        switch self {
        // 「Standard」は有料プランの名前でもあるので、ほかの言語では Original と出す
        case .standard: return String(localized: "標準(アプリの見た目)", defaultValue: "標準")
        case .cool: return String(localized: "かっこいい")
        case .cute: return String(localized: "かわいい")
        }
    }

    /// 画面の明るさ
    var colorScheme: ColorScheme { self == .cute ? .light : .dark }

    /// スイッチ・チェックなど、iPhone の部品の色。標準の見た目は AccentColor(コーラル)のまま
    var tint: Color? { self == .standard ? nil : colors.accent }

    /// 色・段の色・ガラス・文字・角丸
    var values: SkinValues {
        switch self {
        case .standard: return .standard
        case .cool: return .cool
        case .cute: return .cute
        }
    }

    var colors: SkinColors { values.colors }
    var tracks: SkinTracks { values.tracks }
    var glass: SkinGlass { values.glass }
    var fonts: SkinFonts { values.fonts }
    var radius: SkinRadius { values.radius }

    /// 主なボタンの形
    var buttonShape: SkinButtonShape {
        switch self {
        case .standard: return SkinButtonShape(kind: .rounded(14))
        case .cool: return SkinButtonShape(kind: .cut)
        case .cute: return SkinButtonShape(kind: .capsule)
        }
    }

    /// 小さなボタン・札の形(かっこいいだけ、角ばらせる)
    var pillShape: SkinButtonShape { SkinButtonShape(kind: self == .cool ? .rounded(5) : .capsule) }

    /// iPhone の標準のボタン(.bordered など)の形
    var borderShape: ButtonBorderShape { self == .cool ? .roundedRectangle(radius: 5) : .automatic }

    /// 色を、この見た目の画面の明るさで決めてしまう(あとから明るさが変わっても、そのまま)
    func settled(_ color: Color) -> Color {
        let traits = UITraitCollection(userInterfaceStyle: colorScheme == .light ? .light : .dark)
        return Color(uiColor: UIColor(color).resolvedColor(with: traits))
    }

    /// 画面の文字に使う、同梱のフォント(使う前に登録が要る)
    var fontFiles: [String] { self == .cute ? [SkinFonts.puffy, SkinFonts.round] : [] }
}

/// 見た目 1 つ分の値。タイムラインなどは 1 コマのあいだに何百回も読むので、丸ごと写さずに済むよう参照で持つ
final class SkinValues: Sendable {
    let colors: SkinColors
    let tracks: SkinTracks
    let glass: SkinGlass
    let fonts: SkinFonts
    let radius: SkinRadius

    init(colors: SkinColors, tracks: SkinTracks, glass: SkinGlass, fonts: SkinFonts, radius: SkinRadius) {
        self.colors = colors
        self.tracks = tracks
        self.glass = glass
        self.fonts = fonts
        self.radius = radius
    }

    static let standard = SkinValues(colors: .standard, tracks: .standard, glass: .standard, fonts: .standard,
                                     radius: SkinRadius(small: 8, button: 14, card: 18, sheet: 24))
    static let cool = SkinValues(colors: .cool, tracks: .cool, glass: .cool, fonts: .cool,
                                 radius: SkinRadius(small: 3, button: 4, card: 6, sheet: 10))
    static let cute = SkinValues(colors: .cute, tracks: .cute, glass: .cute, fonts: .cute,
                                 radius: SkinRadius(small: 12, button: 22, card: 24, sheet: 32))
}

// MARK: - 選んでいる見た目

@Observable
final class AppSkinStore {
    static let shared = AppSkinStore()
    private static let key = "app.skin"

    private(set) var skin: AppSkin
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = AppSkin(rawValue: defaults.string(forKey: Self.key) ?? "") ?? .standard
        // 文字のフォントは、最初の画面を描く前に登録しておく(ほかのフォントは起動のあとでまとめて登録する)
        BundledFonts.register(files: saved.fontFiles)
        skin = saved
    }

    /// 見た目を変えて覚えておく
    func choose(_ new: AppSkin) {
        guard new != skin else { return }
        BundledFonts.register(files: new.fontFiles)
        defaults.set(new.rawValue, forKey: Self.key)
        skin = new
    }
}

extension EnvironmentValues {
    /// 選んでいる見た目(ボタンの形など、描き直しのきっかけに使う。色は VM から取る)
    @Entry var appSkin: AppSkin = .standard
}

// MARK: - 色

/// 見た目 1 つ分の色
struct SkinColors: Sendable {
    let background: Color
    let surface: Color
    let surfaceRaised: Color
    /// 編集画面の下から出るパネルの地と、その中のカード。標準の見た目は「浮いた面」の上に「カードの面」。
    /// ほかの見た目では逆にして、パネルの中の押せる所(浮いた面の色)が地に埋もれないようにする
    let panel: Color
    let panelCard: Color
    let hairline: Color
    let accent: Color
    let accentSoft: Color
    let onAccent: Color
    /// 白い文字をのせる、濃いめの差し色
    let accentDeep: Color
    /// 文字・アイコンに使う濃いめの差し色
    let accentInk: Color
    let onGlass: Color
    let onQuietGlass: Color
    let robot: Color
    let robotSoft: Color
    let textPrimary: Color
    let textSecondary: Color
    let textDisabled: Color
    /// 地の上でいちばん強い色(暗い見た目では白)。文字・アイコン・選んでいる輪
    let ink: Color
    /// 押せる所の面に、うすくして(0.06〜0.16)使う色
    let wash: Color
    /// ink で塗った面の上の文字
    let onInk: Color
    /// スライダー・くるくるの色
    let control: Color
    /// パネルやツールバーの下に敷く、いちばん奥の色
    let base: Color
    /// サムネイルがまだ無い所
    let placeholder: Color
    /// 差し色の帯・札の上の小さな文字
    let onAccentLabel: Color
    /// 浮いているものの影(明るい画面に黒い影は濃すぎるので、うすい色にする)
    let shadow: Color
    let success: Color
    let warning: Color
    let danger: Color

    static let standard = SkinColors(
        background: .rgb(0x141416), surface: .rgb(0x222225), surfaceRaised: .rgb(0x2C2C30),
        panel: .rgb(0x2C2C30), panelCard: .rgb(0x222225), hairline: .white.opacity(0.09),
        accent: .rgb(0xFF806B), accentSoft: .rgb(0xFF806B).opacity(0.16), onAccent: .rgb(0x141416),
        accentDeep: Color(red: 0.85, green: 0.33, blue: 0.27), accentInk: Color(red: 0.85, green: 0.33, blue: 0.27),
        onGlass: .rgb(0x141416), onQuietGlass: .rgb(0xF5F5F7),
        robot: .rgb(0x75E5BD), robotSoft: .rgb(0x75E5BD).opacity(0.16),
        textPrimary: .rgb(0xF5F5F7), textSecondary: .rgb(0xA1A1AA), textDisabled: .white.opacity(0.32),
        ink: .white, wash: .white, onInk: .black, control: .white, base: .black, placeholder: Color(white: 0.2), onAccentLabel: .white,
        shadow: .black,
        success: .rgb(0x4AD38A), warning: .rgb(0xF5C24B), danger: .rgb(0xFF5C5C))

    static let cool = SkinColors(
        background: .rgb(0x06090E), surface: .rgb(0x10161F), surfaceRaised: .rgb(0x1B2431),
        panel: .rgb(0x10161F), panelCard: .rgb(0x1B2431), hairline: .rgb(0x78BEFF).opacity(0.20),
        accent: .rgb(0x45CBFF), accentSoft: .rgb(0x45CBFF).opacity(0.16), onAccent: .rgb(0x04070C),
        accentDeep: .rgb(0x1573D1), accentInk: .rgb(0x45CBFF),
        onGlass: .rgb(0x04070C), onQuietGlass: .rgb(0xE3EEFA),
        robot: .rgb(0x75E5BD), robotSoft: .rgb(0x75E5BD).opacity(0.16),
        textPrimary: .rgb(0xF2F7FC), textSecondary: .rgb(0x93A5BA), textDisabled: .white.opacity(0.32),
        ink: .white, wash: .rgb(0xA8D0FF), onInk: .black, control: .rgb(0x45CBFF), base: .rgb(0x06090E), placeholder: .rgb(0x232C39),
        onAccentLabel: .rgb(0x04070C), shadow: .black,
        success: .rgb(0x4AD38A), warning: .rgb(0xF5C24B), danger: .rgb(0xFF5F6B))

    /// 明るい画面の色と、映像の上など黒い所(.vmOnVideo())の色の組
    static let cute = SkinColors(
        background: .pair(0xFFF2F7, 0x1C1218), surface: .pair(0xFFFFFF, 0x2A1C24), surfaceRaised: .pair(0xFFE6F0, 0x3A2832),
        panel: .pair(0xFFFFFF, 0x2A1C24), panelCard: .pair(0xFFE6F0, 0x3A2832), hairline: .pair(0xF4C6D9, 0xFFFFFF, darkAlpha: 0.12),
        // 明るい画面のうすい面は、透かさずに塗る(うしろのハートの柄が透けて見えるため)
        accent: .pair(0xC42766, 0xFF8FB8), accentSoft: .pair(0xFFD8E6, 0xFF8FB8, darkAlpha: 0.20),
        onAccent: .pair(0xFFFFFF, 0x3A0F26),
        accentDeep: .rgb(0xD23A78), accentInk: .pair(0xC42766, 0xFF8FB8),
        onGlass: .rgb(0x5A1C3E), onQuietGlass: .rgb(0x8A2F5C),
        robot: .pair(0x137A5B, 0x75E5BD), robotSoft: .pair(0xDDF3EA, 0x75E5BD, darkAlpha: 0.16),
        textPrimary: .pair(0x4A2337, 0xFDF5F8), textSecondary: .pair(0x7F566A, 0xCDB6C1),
        textDisabled: .pair(0x4A2337, 0xFFFFFF, lightAlpha: 0.36, darkAlpha: 0.32),
        ink: .pair(0x4A2337, 0xFFFFFF), wash: .pair(0xD9548C, 0xFFFFFF), onInk: .pair(0xFFFFFF, 0x000000), control: .pair(0xC42766, 0xFF8FB8),
        base: .pair(0xFFF2F7, 0x1C1218), placeholder: .rgb(0xFBD5E3), onAccentLabel: .pair(0xFFFFFF, 0x3A0F26),
        shadow: .pair(0x4A2337, 0x000000, lightAlpha: 0.45),
        success: .pair(0x1B7F4C, 0x4AD38A), warning: .pair(0x955A00, 0xF5C24B), danger: .pair(0xC62828, 0xFF6B6B))
}

/// タイムラインの段の色
struct SkinTracks: Sendable {
    let video: Color
    let audio: Color
    let caption: Color
    let text: Color
    let overlay: Color
    let narration: Color
    let splitAudio: Color
    let linkedAudio: Color
    let drawing: Color
    let effect: Color
    /// 濃い段(音声・重ね・ナレーション・手書き)の上の文字と波形
    let onStrong: Color
    /// うすい段(字幕・テキスト)の上の文字
    let onSoft: Color
    /// 選んでいる要素のふちと、両端のつまみ
    let selectedEdge: Color
    let playhead: Color
    /// 段の左端に浮かべる小さな札(V1・A1 など)と、その文字
    let chip: Color
    let chipInk: Color
    /// 札をうすく透かすか(明るい見た目では、透かすと下のクリップと混ざって読みにくい)
    let chipFades: Bool
    /// ドラッグ中に吸い付いた所の線
    let snapGuide: Color
    /// 段の文字の影の強さ(1 で今の濃さ。色の淡い見た目では付けない)
    let labelShade: Double

    static let standard = SkinTracks(
        video: .rgb(0x3A3A40), audio: .rgb(0x5B7FB8), caption: .rgb(0xB49CF0), text: .rgb(0xE8B86B),
        overlay: Color(red: 0.55, green: 0.36, blue: 0.86), narration: Color(red: 0.93, green: 0.40, blue: 0.26),
        splitAudio: Color(red: 0.30, green: 0.86, blue: 0.46), linkedAudio: Color(red: 0.13, green: 0.55, blue: 0.50),
        drawing: Color(red: 0.86, green: 0.34, blue: 0.56), effect: Color(red: 0.42, green: 0.36, blue: 0.95),
        onStrong: .white, onSoft: .black.opacity(0.85), selectedEdge: .white, playhead: .white,
        chip: .black.opacity(0.75), chipInk: .white, chipFades: true, snapGuide: .yellow, labelShade: 1)

    static let cool = SkinTracks(
        video: .rgb(0x232C39), audio: .rgb(0x2B65BD), caption: .rgb(0x93A2FF), text: .rgb(0x1A978E),
        overlay: .rgb(0x6A50E2), narration: .rgb(0xB046C4), splitAudio: .rgb(0x58E08A), linkedAudio: .rgb(0x3A6F94),
        drawing: .rgb(0xCB3F86), effect: .rgb(0x4C5BF0),
        onStrong: .white, onSoft: .black.opacity(0.85), selectedEdge: .white, playhead: .rgb(0x45CBFF),
        chip: .black.opacity(0.75), chipInk: .white, chipFades: true, snapGuide: .rgb(0xFFE14D), labelShade: 1)

    static let cute = SkinTracks(
        video: .rgb(0xFBD5E3), audio: .rgb(0xAFD9F8), caption: .rgb(0xDACBFF), text: .rgb(0xFFDA9E),
        overlay: .rgb(0xE6BEF3), narration: .rgb(0xFFC4AC), splitAudio: .rgb(0x8FDDB0), linkedAudio: .rgb(0xA6E3DA),
        drawing: .rgb(0xFFB8D4), effect: .rgb(0xC6CAFF),
        onStrong: .rgb(0x4A2337), onSoft: .rgb(0x4A2337), selectedEdge: .rgb(0xC42766), playhead: .rgb(0xC42766),
        chip: .rgb(0xFFD8E6), chipInk: .rgb(0x4A2337), chipFades: false, snapGuide: .rgb(0x7A3FD0), labelShade: 0)
}

/// ステンドグラスのボタンの色
struct SkinGlass: Sendable {
    typealias Tone = (red: Double, green: Double, blue: Double)

    /// ボタン 1 種類分。左端(from)から右端(to)へ色が変わり、ガラスごとに明暗が付く
    struct Pane: Sendable {
        let from: Tone
        let to: Tone
        /// 明暗の強さ(1 で標準の見た目と同じ)
        var depth: Double = 1
        /// 明るい見た目用。暗いガラスに混ぜる濃い色(左端・右端)で、明るいガラスには白を混ぜる。
        /// 淡い色は、ただ暗くすると灰色に濁るため
        var rich: (from: Tone, to: Tone)?

        /// x は左端 0〜右端 1。shade はガラスの明るさ(1 が真ん中。0.78〜1.22)
        func color(x: Double, shade: Double) -> Color {
            let t = min(max(x, 0), 1)
            let base = Self.mix(from, to, t)
            let tone: Tone
            if let rich, shade < 1 {
                tone = Self.mix(base, Self.mix(rich.from, rich.to, t), min((1 - shade) * 2, 1))
            } else if rich != nil {
                tone = Self.mix(base, (1, 1, 1), min((shade - 1) * 2.2, 1))
            } else {
                let light = 1 + (shade - 1) * depth
                tone = (base.red * light, base.green * light, base.blue * light)
            }
            return Color(red: min(max(tone.red, 0), 1), green: min(max(tone.green, 0), 1), blue: min(max(tone.blue, 0), 1))
        }

        private static func mix(_ a: Tone, _ b: Tone, _ t: Double) -> Tone {
            (a.red + (b.red - a.red) * t, a.green + (b.green - a.green) * t, a.blue + (b.blue - a.blue) * t)
        }
    }

    /// 主なボタン
    let main: Pane
    /// 2 番目のボタン用の、落ち着いたガラスと、その細い枠
    let quiet: Pane
    let quietLine: Color

    static let standard = SkinGlass(
        main: Pane(from: (1.0, 0.62, 0.42), to: (0.98, 0.45, 0.47)),
        quiet: Pane(from: (0.17, 0.17, 0.19), to: (0.21, 0.19, 0.20)), quietLine: .white.opacity(0.09))
    static let cool = SkinGlass(
        main: Pane(from: (0.25, 0.86, 1.0), to: (0.45, 0.58, 1.0), depth: 1.1),
        quiet: Pane(from: (0.10, 0.14, 0.21), to: (0.15, 0.18, 0.30), depth: 1.4), quietLine: .rgb(0x78BEFF).opacity(0.20))
    static let cute = SkinGlass(
        main: Pane(from: (1.0, 0.69, 0.82), to: (0.92, 0.75, 1.0), rich: (from: (1.0, 0.45, 0.68), to: (0.80, 0.55, 1.0))),
        quiet: Pane(from: (1.0, 0.925, 0.96), to: (0.965, 0.925, 1.0), rich: (from: (1.0, 0.80, 0.89), to: (0.89, 0.81, 1.0))),
        quietLine: .rgb(0xF4A9C8))
}

extension Color {
    fileprivate static func rgb(_ hex: UInt32) -> Color {
        Color(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }

    /// 明るい画面の色と、黒い所の色
    fileprivate static func pair(_ light: UInt32, _ dark: UInt32, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) -> Color {
        func color(_ hex: UInt32, _ alpha: CGFloat) -> UIColor {
            UIColor(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
        }
        let lightColor = color(light, lightAlpha)
        let darkColor = color(dark, darkAlpha)
        return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? darkColor : lightColor })
    }
}

// MARK: - 文字・角丸

/// 画面の文字。どれも「文字サイズ」の設定に合わせて大きさが変わる
struct SkinFonts: Sendable {
    let largeTitle: Font
    let title: Font
    let heading: Font
    let body: Font
    let caption: Font
    /// 画面の中の、少し小さい題名
    let subtitle: Font
    /// 編集画面の下から出るパネルの題名
    let panelTitle: Font
    /// 編集画面の上の「書き出し」など、小さめのボタンの文字
    let smallButton: Font
    /// ツールバーのボタン名(小さくても読める太さ)
    let toolLabel: Font
    /// 時刻・長さ(桁がずれないよう等幅数字)
    let time: Font
    /// 編集画面の小さなボタン
    let pill: Font
    /// 編集画面の、大きさを決めてある小さな文字(ツールの名前・チップなど)に使うフォント。nil なら iPhone の標準
    var fixedName: String?

    /// 「文字サイズ」の設定で大きさが変わらない文字
    func fixed(_ size: CGFloat, weight: Font.Weight) -> Font {
        fixedName.map { Font.custom($0, fixedSize: size) } ?? .system(size: size, weight: weight)
    }

    /// 太さを付けた小さめの文字(ボタンや項目の名前)。「文字サイズ」の設定に合わせて大きさが変わる
    func label(_ style: Font.TextStyle, _ weight: Font.Weight) -> Font {
        guard let fixedName else { return .system(style).weight(weight) }
        let size: CGFloat = switch style {
        case .subheadline: 15
        case .footnote: 13
        case .caption: 12
        case .caption2: 11
        default: 17
        }
        return .custom(fixedName, size: size, relativeTo: style)
    }

    // 自作の文字(.custom)は、外側に .fontDesign を付けると iPhone の標準の文字に戻ってしまう。英数字を丸くするのは、ここで 1 つずつ指定する

    /// 自作の「ぷにまるポップ」と、丸いゴシック(どちらも同梱。BundledFonts)。
    /// ぷにまるポップは太いので、漢字がつぶれない大きな題名だけに使う
    static let puffy = "VMPunimaru-Regular"
    static let round = "ZenMaruGothic-Bold"

    static let standard = SkinFonts(
        largeTitle: .largeTitle.weight(.bold), title: .title2.weight(.bold), heading: .headline, body: .body,
        caption: .footnote, subtitle: .title3.weight(.bold), panelTitle: .subheadline.weight(.semibold), smallButton: .subheadline.weight(.bold),
        toolLabel: .caption2.weight(.semibold), time: .footnote.monospacedDigit(), pill: .footnote.weight(.semibold))

    static let cool = SkinFonts(
        largeTitle: .largeTitle.weight(.black).width(.expanded), title: .title2.weight(.heavy), heading: .headline.weight(.heavy),
        body: .body, caption: .footnote, subtitle: .title3.weight(.heavy), panelTitle: .subheadline.weight(.heavy), smallButton: .subheadline.weight(.heavy),
        toolLabel: .caption2.weight(.bold), time: .system(.footnote, design: .monospaced), pill: .footnote.weight(.bold))

    static let cute = SkinFonts(
        largeTitle: .custom(puffy, size: 32, relativeTo: .largeTitle), title: .custom(round, size: 21, relativeTo: .title2),
        heading: .custom(round, size: 17, relativeTo: .headline), body: .system(.body, design: .rounded),
        caption: .system(.footnote, design: .rounded), subtitle: .custom(round, size: 19, relativeTo: .title3),
        panelTitle: .custom(round, size: 16, relativeTo: .subheadline), smallButton: .custom(round, size: 14, relativeTo: .subheadline),
        toolLabel: .custom(round, size: 11, relativeTo: .caption2), time: .system(.footnote, design: .rounded).monospacedDigit(),
        pill: .custom(round, size: 13, relativeTo: .footnote), fixedName: round)
}

struct SkinRadius: Sendable {
    let small: CGFloat
    let button: CGFloat
    let card: CGFloat
    let sheet: CGFloat
}

// MARK: - 形

/// 主なボタンの形: 角丸・まる・左上と右下を斜めに落とした形
struct SkinButtonShape: InsettableShape {
    enum Kind: Sendable, Equatable {
        case rounded(CGFloat)
        case capsule
        case cut
    }

    var kind: Kind
    var insetAmount: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: insetAmount, dy: insetAmount)
        guard r.width > 0, r.height > 0 else { return Path() }
        switch kind {
        case .rounded(let radius):
            return RoundedRectangle(cornerRadius: max(radius - insetAmount, 0), style: .continuous).path(in: r)
        case .capsule:
            return Capsule(style: .continuous).path(in: r)
        case .cut:
            // 高さの 3 割(大きいボタンでも 14pt まで)を斜めに落とす
            let c = min(r.height * 0.3, r.width / 3, 14)
            var p = Path()
            p.move(to: CGPoint(x: r.minX + c, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - c))
            p.addLine(to: CGPoint(x: r.maxX - c, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX, y: r.minY + c))
            p.closeSubpath()
            return p
        }
    }

    func inset(by amount: CGFloat) -> SkinButtonShape {
        var shape = self
        shape.insetAmount += amount
        return shape
    }
}

// MARK: - 画面の地

/// 画面全体の地。かっこいいは右上の光の筋、かわいいはうすいハートの柄
struct SkinBackdrop: View {
    /// nil なら、いま選んでいる見た目
    var skin: AppSkin?

    var body: some View {
        let current = skin ?? AppSkinStore.shared.skin
        ZStack {
            current.colors.background
            switch current {
            case .standard: EmptyView()
            case .cool: Self.streaks(accent: current.colors.accent)
            case .cute: Self.hearts
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private static func streaks(accent: Color) -> some View {
        Canvas { context, size in
            let glow = CGRect(x: 0, y: 0, width: size.width, height: min(size.height, 300))
            context.fill(Path(glow), with: .linearGradient(
                Gradient(colors: [Color(red: 0.05, green: 0.12, blue: 0.20), Color(red: 0.05, green: 0.12, blue: 0.20).opacity(0)]),
                startPoint: .zero, endPoint: CGPoint(x: 0, y: glow.maxY)))
            // 右上から左下へ、だんだん消える筋
            var lines = Path()
            for index in 0..<9 {
                let x = size.width - CGFloat(index) * 26 + 40
                lines.move(to: CGPoint(x: x, y: 0))
                lines.addLine(to: CGPoint(x: x - 230, y: 230))
            }
            context.stroke(lines, with: .linearGradient(
                Gradient(colors: [accent.opacity(0.34), accent.opacity(0)]),
                startPoint: CGPoint(x: size.width, y: 0), endPoint: CGPoint(x: size.width - 210, y: 190)), lineWidth: 1)
        }
    }

    private static var hearts: some View {
        Canvas { context, size in
            let step: CGFloat = 68
            let color = GraphicsContext.Shading.color(Color(uiColor: UIColor {
                $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.04) : UIColor(red: 1, green: 0.898, blue: 0.936, alpha: 1)
            }))
            var y: CGFloat = 0
            while y < size.height {
                var x: CGFloat = 0
                while x < size.width {
                    context.fill(heart(center: CGPoint(x: x + 14, y: y + 14), width: 12), with: color)
                    context.fill(heart(center: CGPoint(x: x + 48, y: y + 48), width: 12), with: color)
                    for dot in [CGPoint(x: x + 48, y: y + 14), CGPoint(x: x + 14, y: y + 48)] {
                        context.fill(Path(ellipseIn: CGRect(x: dot.x - 2.4, y: dot.y - 2.4, width: 4.8, height: 4.8)), with: color)
                    }
                    x += step
                }
                y += step
            }
        }
    }

    static func heart(center: CGPoint, width: CGFloat) -> Path {
        let w = width
        let h = width * 0.9
        let top = CGPoint(x: center.x, y: center.y - h * 0.22)
        let bottom = CGPoint(x: center.x, y: center.y + h * 0.5)
        var p = Path()
        p.move(to: bottom)
        p.addCurve(to: top, control1: CGPoint(x: center.x - w * 0.95, y: center.y - h * 0.02),
                   control2: CGPoint(x: center.x - w * 0.42, y: center.y - h * 0.86))
        p.addCurve(to: bottom, control1: CGPoint(x: center.x + w * 0.42, y: center.y - h * 0.86),
                   control2: CGPoint(x: center.x + w * 0.95, y: center.y - h * 0.02))
        p.closeSubpath()
        return p
    }
}

// MARK: - 画面に付けるもの

private struct SkinRootModifier: ViewModifier {
    func body(content: Content) -> some View {
        let skin = AppSkinStore.shared.skin
        content
            .preferredColorScheme(skin.colorScheme)
            .tint(skin.tint)
            .buttonBorderShape(skin.borderShape)
            .environment(\.appSkin, skin)
            .onAppear {
                if skin != .standard { SkinChrome.apply(skin) }
            }
    }
}

private struct SkinSchemeModifier: ViewModifier {
    func body(content: Content) -> some View {
        content.preferredColorScheme(AppSkinStore.shared.skin.colorScheme)
    }
}

private struct SkinListModifier: ViewModifier {
    let drawsGround: Bool

    func body(content: Content) -> some View {
        let isStandard = AppSkinStore.shared.skin == .standard
        content
            .scrollContentBackground(isStandard ? .automatic : .hidden)
            .background {
                if !isStandard, drawsGround { SkinBackdrop().ignoresSafeArea() }
            }
    }
}

/// 画面の上のバーの地。色で塗るとバーの題名が iPhone の標準の文字になるので、標準の見た目だけ塗る。
/// (見た目を選ぶときに開いている画面には使わない。中身が作り直されるため)
private struct SkinBarModifier: ViewModifier {
    func body(content: Content) -> some View {
        if AppSkinStore.shared.skin == .standard {
            content.toolbarBackground(VM.Palette.background, for: .navigationBar)
        } else {
            content
        }
    }
}

/// プロジェクト一覧のバーの地。バーの後ろに、画面の地と同じ絵の帯を置いて、下を通る中身を隠す。
/// 大きな題名の段には敷かない(iOS 26 からの大きな題名は一覧といっしょに動くので、帯の下に隠れてしまう)。
/// この画面は見た目を選ぶときに開いている。SkinBarModifier のように塗ると、変えたあとも題名が前の見た目の文字で残る
private struct SkinHomeBarModifier: ViewModifier {
    /// 画面の上の端からバーまで(時計などの所)
    let screenTop: CGFloat
    /// ボタンが並ぶ段の高さ(iOS 26 から。それより前は 44pt で、大きな題名はバーの上に描かれるので、少し長くても隠れない)
    private static let barHeight: CGFloat = 54

    /// 帯の下の端。top は中身が始まる所。iPhone Duo では題名もボタンと同じ段に入るので、バーは中身のすぐ上まである
    private func barBottom(top: CGFloat) -> CGFloat {
        let hasTitleBelow = top > screenTop + Self.barHeight + 30
        return hasTitleBelow ? screenTop + Self.barHeight : top
    }

    func body(content: Content) -> some View {
        edge(content)
            .overlay(alignment: .top) { band }
            .background { StandardHomeTitle(isStandard: AppSkinStore.shared.skin == .standard).accessibilityHidden(true) }
    }

    /// 一覧がバーの下を通るときの、iPhone のぼかし(iOS 26 から)は、帯で隠すので要らない
    @ViewBuilder private func edge(_ content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.scrollEdgeEffectHidden(true, for: .top)
        } else {
            content
        }
    }

    private var band: some View {
        GeometryReader { space in
            let insets = space.safeAreaInsets
            // 画面全体の大きさで描いてからバーの高さに切ると、柄が後ろの地とつながる
            SkinBackdrop()
                .frame(width: space.size.width + insets.leading + insets.trailing,
                       height: space.size.height + insets.top + insets.bottom)
                .frame(height: barBottom(top: insets.top), alignment: .top)
                .clipped()
                .offset(x: -insets.leading, y: -insets.top)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// 標準の見た目の、一覧の大きな題名の大きさ。右に時刻などの列がある iPhone(iPhone Duo)では、バーを色で塗らないと
/// 題名がひとまわり小さくなるので、塗っていたとき(1.12.140 まで)と同じ大きさを入れる。
/// ほかの iPhone は何もしなくても同じ大きさで、ほかの見た目の文字は SkinChrome が入れる
private struct StandardHomeTitle: UIViewControllerRepresentable {
    let isStandard: Bool

    func makeUIViewController(context: Context) -> Holder {
        let holder = Holder()
        holder.view.isUserInteractionEnabled = false
        return holder
    }

    func updateUIViewController(_ holder: Holder, context: Context) {
        holder.isStandard = isStandard
        holder.dress()
    }

    final class Holder: UIViewController {
        var isStandard = false

        override func viewIsAppearing(_ animated: Bool) {
            super.viewIsAppearing(animated)
            dress()
        }

        /// 折りたたみの iPhone を開いた・閉じたとき
        override func viewSafeAreaInsetsDidChange() {
            super.viewSafeAreaInsetsDidChange()
            dress()
        }

        func dress() {
            guard isStandard, let window = view.window, let bar = navigationController?.navigationBar else { return }
            let hasSideColumn = max(window.safeAreaInsets.left, window.safeAreaInsets.right) > 40
            let font = hasSideColumn ? UIFontMetrics(forTextStyle: .largeTitle).scaledFont(for: .systemFont(ofSize: 34, weight: .bold)) : nil
            guard bar.largeTitleTextAttributes?[.font] as? UIFont != font else { return }
            bar.largeTitleTextAttributes = font.map { [.font: $0] }
        }
    }
}

extension View {
    /// いちばん外側の画面(と、UIKit から直接出す画面)に付ける。明るさ・部品の色・文字の形を見た目に合わせる
    func vmSkinRoot() -> some View { modifier(SkinRootModifier()) }

    /// シートなど、外側と別に出る画面の明るさを見た目に合わせる
    func vmScheme() -> some View { modifier(SkinSchemeModifier()) }

    /// iPhone の標準の地の色で出している一覧(Form・List)に付ける。標準の見た目では標準の色のまま。
    /// ふつうは、行の色もまとめて合わせる VMForm・VMList を使う
    /// drawsGround: false なら地を描かない(外側の画面が、もう地を描いているとき)
    func vmListBackground(drawsGround: Bool = true) -> some View { modifier(SkinListModifier(drawsGround: drawsGround)) }

    /// 画面の上のバーの地(標準の見た目は画面の地と同じ色。ほかの見た目は塗らず、後ろの地を見せる)
    func vmBarBackground() -> some View { modifier(SkinBarModifier()) }

    /// プロジェクト一覧のバーの地(画面の地と同じ絵。開いたまま見た目を変えても、中身も題名も崩れない)。
    /// ScrollView そのものに付ける(外側に付けると、そこから開くシートにも効く)。
    /// screenTop: 画面の上の端からバーまで(NavigationStack の外側で測った safeAreaInsets.top)
    func vmHomeBarBackground(screenTop: CGFloat) -> some View { modifier(SkinHomeBarModifier(screenTop: screenTop)) }

    /// 上のバーに並ぶアイコンの色を、星のアイコンとそろえる(標準の見た目では iPhone の標準のまま)。
    /// 決めずにおくと、ガラスの上のアイコンだけ iPhone が明るい別の色にすることがある
    @ViewBuilder func vmBarIcon() -> some View {
        if VM.skin == .standard { self } else { foregroundStyle(VM.Palette.accentInk) }
    }

    /// 一覧の行の面の色。標準の見た目では iPhone の標準の色のまま。
    /// 開いたまま見た目を変えると、行の面だけ前の明るさの色で残るので、画面の明るさで変わらない色にして渡す
    func vmRowSurface(_ color: Color = VM.Palette.surface) -> some View {
        listRowBackground(VM.skin == .standard ? nil : VM.skin.settled(color))
    }

    /// 映像の上や黒い画面の中身に付ける。明るい見た目でも、文字・アイコンが黒の上で読める色になる
    func vmOnVideo() -> some View { environment(\.colorScheme, .dark) }
}

/// 設定などの一覧(Form)。地と行の色を見た目に合わせる
struct VMForm<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        Form { content().vmRowSurface() }.vmListBackground()
    }
}

/// 一覧(List)。地と行の色を見た目に合わせる
struct VMList<Content: View>: View {
    /// false なら地を描かない(外側の画面が、もう地を描いているとき)
    var drawsGround = true
    @ViewBuilder let content: () -> Content

    var body: some View {
        List { content().vmRowSurface() }.vmListBackground(drawsGround: drawsGround)
    }
}

// MARK: - 切り替え

/// SwiftUI の外にある部品(画面の上の題名・お知らせのボタン)を見た目に合わせる
@MainActor
enum SkinChrome {
    /// これから作る画面の題名を見た目に合わせる。アプリの起動時(まだ画面が無いとき)にも呼べる
    static func prepare(_ skin: AppSkin) {
        UINavigationBar.appearance().titleTextAttributes = titleAttributes(skin, large: false)
        UINavigationBar.appearance().largeTitleTextAttributes = titleAttributes(skin, large: true)
    }

    /// 画面の上の長い題名を「…」で切らずに、小さくして全部見せる(どの見た目でも。入りきる題名は今までと同じ)。
    /// アプリの起動時に 1 回呼ぶ
    static func fitLongTitles() {
        let barLabels = UILabel.appearance(whenContainedInInstancesOf: [UINavigationBar.self])
        barLabels.adjustsFontSizeToFitWidth = true
        barLabels.minimumScaleFactor = 0.6
    }

    /// 出ている画面も合わせる(最初の画面が出たときと、見た目を変えたとき)
    static func apply(_ skin: AppSkin) {
        prepare(skin)
        let title = titleAttributes(skin, large: false)
        let largeTitle = titleAttributes(skin, large: true)
        for window in windows {
            window.tintColor = skin.tint.map { UIColor($0) }
            // すでに出ている画面の題名
            for bar in navigationBars(in: window) {
                bar.titleTextAttributes = title
                bar.largeTitleTextAttributes = largeTitle
                bar.setNeedsLayout()
            }
        }
    }

    /// 見た目を変える。今の画面の写しを上に重ねて、ふわっと入れ替える
    static func change(to skin: AppSkin) {
        guard skin != AppSkinStore.shared.skin else { return }
        let covers = UIAccessibility.isReduceMotionEnabled ? [] : windows.compactMap { window -> UIView? in
            guard let cover = window.snapshotView(afterScreenUpdates: false) else { return nil }
            cover.isUserInteractionEnabled = false
            window.addSubview(cover)
            return cover
        }
        AppSkinStore.shared.choose(skin)
        apply(skin)
        UIView.animate(withDuration: 0.35, delay: 0.08, options: [.curveEaseOut, .allowUserInteraction]) {
            covers.forEach { $0.alpha = 0 }
        } completion: { _ in
            covers.forEach { $0.removeFromSuperview() }
        }
    }

    private static var windows: [UIWindow] {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
    }

    private static func navigationBars(in view: UIView) -> [UINavigationBar] {
        if let bar = view as? UINavigationBar { return [bar] }
        return view.subviews.flatMap { navigationBars(in: $0) }
    }

    /// 大きな題名の大きさ。英語などは題名が長く、日本語と同じ大きさだと途中で切れるので小さめにする
    private static let largeTitleSize: CGFloat =
        (Bundle.main.preferredLocalizations.first ?? "ja").lowercased().hasPrefix("ja") ? 32 : 26

    /// 画面の上の題名。標準の見た目は iPhone の標準
    private static func titleAttributes(_ skin: AppSkin, large: Bool) -> [NSAttributedString.Key: Any]? {
        let font: UIFont
        switch skin {
        case .standard:
            return nil
        case .cool:
            // 少し斜めに倒した太い文字
            let base = large ? UIFont.systemFont(ofSize: largeTitleSize, weight: .black, width: .expanded)
                : UIFont.systemFont(ofSize: 17, weight: .heavy)
            let slant = CGAffineTransform(a: 1, b: 0, c: large ? 0.16 : 0.1, d: 1, tx: 0, ty: 0)
            font = UIFont(descriptor: base.fontDescriptor.withMatrix(slant), size: base.pointSize)
        case .cute:
            let name = large ? SkinFonts.puffy : SkinFonts.round
            guard let custom = UIFont(name: name, size: large ? largeTitleSize : 17) else { return nil }
            font = custom
        }
        let scaled = UIFontMetrics(forTextStyle: large ? .largeTitle : .headline)
            .scaledFont(for: font, maximumPointSize: large ? 44 : 24)
        return [.font: scaled, .foregroundColor: UIColor(skin.colors.textPrimary)]
    }
}
