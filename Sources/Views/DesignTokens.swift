import SwiftUI

// =====================================================================
// デザインの決まり(2026-12 リニューアル「D 夜のコーラル + ロボット」。見た目の切り替えは AppSkin.swift)
// 新しく書く画面・直す画面は、色・文字・角丸・余白をここから取る。
// アプリの操作画面だけに使う。動画の中の字幕・テロップ・書き出し結果には使わない。
// =====================================================================

enum VM {
    /// 選んでいる見た目(設定の「アプリの見た目」)。下の値はどれも、読んだときの見た目のものを返す
    static var skin: AppSkin { AppSkinStore.shared.skin }

    // MARK: 色(見た目ごとの値は AppSkin.swift の SkinColors)

    enum Palette {
        private static var colors: SkinColors { VM.skin.colors }

        /// 画面全体の地
        static var background: Color { colors.background }
        /// カード・パネルの面
        static var surface: Color { colors.surface }
        /// 浮き上がった面(シート・メニュー・選んでいる行)
        static var surfaceRaised: Color { colors.surfaceRaised }
        /// プレビューのまわり(映像の色を正しく見るため、色味のない黒。どの見た目でも同じ)
        static let preview = Color.black
        /// カードの細い境界線
        static var hairline: Color { colors.hairline }

        /// 差し色(スタンダードはコーラル)。主な操作・選んでいる印に 1 色だけ使う
        static var accent: Color { colors.accent }
        /// 差し色の淡い面(選んでいるツールの背景など)
        static var accentSoft: Color { colors.accentSoft }
        /// 差し色で塗ったボタンの上の文字
        static var onAccent: Color { colors.onAccent }
        /// 白い文字をのせる、濃いめの差し色の面
        static var accentDeep: Color { colors.accentDeep }
        /// 濃いめの差し色の文字・アイコン・線
        static var accentInk: Color { colors.accentInk }
        /// ステンドグラスのボタンの上の文字(主なボタン・2 番目のボタン)
        static var onGlass: Color { colors.onGlass }
        static var onQuietGlass: Color { colors.onQuietGlass }

        /// ロボットの色(ミント)。ロボット・おまかせ編集・処理中の飾りだけに使う
        static var robot: Color { colors.robot }
        static var robotSoft: Color { colors.robotSoft }

        /// 文字
        static var textPrimary: Color { colors.textPrimary }
        static var textSecondary: Color { colors.textSecondary }
        static var textDisabled: Color { colors.textDisabled }

        /// 地の上でいちばん強い色(暗い見た目では白)。文字・アイコン・選んでいる輪に使う。
        /// うすくすれば(opacity 0.06〜0.16)、押せる所の面になる
        static var ink: Color { colors.ink }
        /// ink で塗った面(選んでいるチップなど)の上の文字
        static var onInk: Color { colors.onInk }
        /// スライダー・くるくるの色
        static var control: Color { colors.control }
        /// パネルやツールバーの下に敷く、いちばん奥の色
        static var base: Color { colors.base }
        /// サムネイルがまだ無い所
        static var placeholder: Color { colors.placeholder }
        /// 差し色の帯・札の上の小さな文字
        static var onAccentLabel: Color { colors.onAccentLabel }
        /// 画面の上に重ねて出す小さなカードの面(スタンダードはすりガラス)
        static var floating: AnyShapeStyle {
            VM.skin == .standard ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(colors.surface)
        }

        /// 状態
        static var success: Color { colors.success }
        static var warning: Color { colors.warning }
        static var danger: Color { colors.danger }
    }

    /// タイムラインの段の色(種類ごとに 1 色。選んでいる印は差し色の枠)
    enum Track {
        private static var tracks: SkinTracks { VM.skin.tracks }

        static var video: Color { tracks.video }
        static var audio: Color { tracks.audio }
        static var caption: Color { tracks.caption }
        static var text: Color { tracks.text }
        static var overlay: Color { tracks.overlay }
        static var narration: Color { tracks.narration }
        static var splitAudio: Color { tracks.splitAudio }
        static var linkedAudio: Color { tracks.linkedAudio }
        static var drawing: Color { tracks.drawing }
        static var effect: Color { tracks.effect }
        /// 濃い段(音声・重ね・ナレーション・手書き)の上の文字と波形
        static var onStrong: Color { tracks.onStrong }
        /// うすい段(字幕・テキスト)の上の文字
        static var onSoft: Color { tracks.onSoft }
        static var selection: Color { Palette.accent }
        /// 選んでいる字幕・テキスト・音声のふち
        static var selectedEdge: Color { tracks.selectedEdge }
        static var playhead: Color { tracks.playhead }
        /// 段の左端に浮かべる小さな札
        static var chip: Color { tracks.chip }
        /// ドラッグ中に吸い付いた所の線
        static var snapGuide: Color { tracks.snapGuide }
        /// 段の文字の影
        static func labelShadow(_ opacity: Double) -> Color { Color.black.opacity(opacity * tracks.labelShade) }
    }

    // MARK: 文字(Dynamic Type に合わせて大きさが変わる組み合わせだけを使う)

    enum Font {
        private static var fonts: SkinFonts { VM.skin.fonts }

        static var largeTitle: SwiftUI.Font { fonts.largeTitle }
        static var title: SwiftUI.Font { fonts.title }
        static var heading: SwiftUI.Font { fonts.heading }
        static var body: SwiftUI.Font { fonts.body }
        static var caption: SwiftUI.Font { fonts.caption }
        /// ツールバーのボタン名(小さくても読める太さ)
        static var toolLabel: SwiftUI.Font { fonts.toolLabel }
        /// 時刻・長さ(桁がずれないよう等幅数字)
        static var time: SwiftUI.Font { fonts.time }
    }

    // MARK: 角丸・余白

    enum Radius {
        static var small: CGFloat { VM.skin.radius.small }
        static var button: CGFloat { VM.skin.radius.button }
        static var card: CGFloat { VM.skin.radius.card }
        static var sheet: CGFloat { VM.skin.radius.sheet }
    }

    enum Space {
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
    }
}

// MARK: - 部品

/// 主な操作のボタン(1 画面に 1 つまで): 差し色のステンドグラス
struct VMPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    /// 見た目を変えたときに描き直す
    @Environment(\.appSkin) private var skin
    var fullWidth = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(VM.Font.heading)
            .foregroundStyle(VM.Palette.onGlass)
            .padding(.horizontal, VM.Space.l)
            .padding(.vertical, VM.Space.m)
            .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: 44)
            .background(FacetedBrandBackground())
            .opacity(isEnabled ? (configuration.isPressed ? 0.82 : 1) : 0.4)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
    }
}

/// 2 番目の操作のボタン: 落ち着いた色のガラス + 細い枠
struct VMSecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.appSkin) private var skin
    var fullWidth = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(VM.Font.heading)
            .foregroundStyle(VM.Palette.onQuietGlass)
            .padding(.horizontal, VM.Space.l)
            .padding(.vertical, VM.Space.m)
            .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: 44)
            .background(FacetedBrandBackground(dark: true))
            .overlay(VM.skin.buttonShape.strokeBorder(VM.Palette.hairline))
            .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.4)
    }
}

extension View {
    /// カードの見た目(面の色 + 細い枠 + 角丸)
    func vmCard(padding: CGFloat = VM.Space.l) -> some View {
        self.padding(padding)
            .background(VM.Palette.surface, in: RoundedRectangle(cornerRadius: VM.Radius.card, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: VM.Radius.card, style: .continuous).strokeBorder(VM.Palette.hairline))
    }

    /// 画面全体の地(見た目によって、うすい柄が付く)
    func vmScreenBackground() -> some View {
        self.background(SkinBackdrop().ignoresSafeArea())
    }
}
