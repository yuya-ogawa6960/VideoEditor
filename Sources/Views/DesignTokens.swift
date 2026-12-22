import SwiftUI

// =====================================================================
// デザインの決まり(2026-12 リニューアル「D 夜のコーラル + ロボット」)
// 新しく書く画面・直す画面は、色・文字・角丸・余白をここから取る。
// アプリの操作画面だけに使う。動画の中の字幕・テロップ・書き出し結果には使わない。
// =====================================================================

enum VM {
    // MARK: 色

    enum Palette {
        /// 画面全体の地
        static let background = Color(red: 0x14 / 255, green: 0x14 / 255, blue: 0x16 / 255)
        /// カード・パネルの面
        static let surface = Color(red: 0x22 / 255, green: 0x22 / 255, blue: 0x25 / 255)
        /// 浮き上がった面(シート・メニュー・選んでいる行)
        static let surfaceRaised = Color(red: 0x2C / 255, green: 0x2C / 255, blue: 0x30 / 255)
        /// プレビューのまわり(映像の色を正しく見るため、色味のない黒)
        static let preview = Color.black
        /// カードの細い境界線
        static let hairline = Color.white.opacity(0.09)

        /// 差し色(コーラル)。主な操作・選んでいる印に 1 色だけ使う
        static let accent = Color(red: 0xFF / 255, green: 0x80 / 255, blue: 0x6B / 255)
        /// 差し色の淡い面(選んでいるツールの背景など)
        static let accentSoft = Color(red: 0xFF / 255, green: 0x80 / 255, blue: 0x6B / 255).opacity(0.16)
        /// 差し色で塗ったボタンの上の文字(コーラルに白文字は読みにくいので黒系)
        static let onAccent = Color(red: 0x14 / 255, green: 0x14 / 255, blue: 0x16 / 255)

        /// ロボットの色(ミント)。ロボット・おまかせ編集・処理中の飾りだけに使う
        static let robot = Color(red: 0x75 / 255, green: 0xE5 / 255, blue: 0xBD / 255)
        static let robotSoft = Color(red: 0x75 / 255, green: 0xE5 / 255, blue: 0xBD / 255).opacity(0.16)

        /// 文字
        static let textPrimary = Color(red: 0xF5 / 255, green: 0xF5 / 255, blue: 0xF7 / 255)
        static let textSecondary = Color(red: 0xA1 / 255, green: 0xA1 / 255, blue: 0xAA / 255)
        static let textDisabled = Color.white.opacity(0.32)

        /// 状態
        static let success = Color(red: 0x4A / 255, green: 0xD3 / 255, blue: 0x8A / 255)
        static let warning = Color(red: 0xF5 / 255, green: 0xC2 / 255, blue: 0x4B / 255)
        static let danger = Color(red: 0xFF / 255, green: 0x5C / 255, blue: 0x5C / 255)
    }

    /// タイムラインの段の色(種類ごとに 1 色。選んでいる印はコーラルの枠)
    enum Track {
        static let video = Color(red: 0x3A / 255, green: 0x3A / 255, blue: 0x40 / 255)
        static let audio = Color(red: 0x5B / 255, green: 0x7F / 255, blue: 0xB8 / 255)   // くすんだ青
        static let caption = Color(red: 0xB4 / 255, green: 0x9C / 255, blue: 0xF0 / 255) // ラベンダー
        static let text = Color(red: 0xE8 / 255, green: 0xB8 / 255, blue: 0x6B / 255)    // 砂色
        static let selection = Palette.accent
        static let playhead = Color.white
    }

    // MARK: 文字(Dynamic Type に合わせて大きさが変わる組み合わせだけを使う)

    enum Font {
        static let largeTitle = SwiftUI.Font.largeTitle.weight(.bold)
        static let title = SwiftUI.Font.title2.weight(.bold)
        static let heading = SwiftUI.Font.headline
        static let body = SwiftUI.Font.body
        static let caption = SwiftUI.Font.footnote
        /// ツールバーのボタン名(小さくても読める太さ)
        static let toolLabel = SwiftUI.Font.caption2.weight(.semibold)
        /// 時刻・長さ(桁がずれないよう等幅数字)
        static let time = SwiftUI.Font.footnote.monospacedDigit()
    }

    // MARK: 角丸・余白

    enum Radius {
        static let small: CGFloat = 8
        static let button: CGFloat = 14
        static let card: CGFloat = 18
        static let sheet: CGFloat = 24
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

/// 主な操作のボタン(1 画面に 1 つまで): コーラルの塗り + 黒系の文字
struct VMPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    var fullWidth = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(VM.Font.heading)
            .foregroundStyle(VM.Palette.onAccent)
            .padding(.horizontal, VM.Space.l)
            .padding(.vertical, VM.Space.m)
            .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: 44)
            .background(VM.Palette.accent, in: RoundedRectangle(cornerRadius: VM.Radius.button, style: .continuous))
            .opacity(isEnabled ? (configuration.isPressed ? 0.82 : 1) : 0.4)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
    }
}

/// 2 番目の操作のボタン: 面の色 + 細い枠
struct VMSecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    var fullWidth = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(VM.Font.heading)
            .foregroundStyle(VM.Palette.textPrimary)
            .padding(.horizontal, VM.Space.l)
            .padding(.vertical, VM.Space.m)
            .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: 44)
            .background(VM.Palette.surface, in: RoundedRectangle(cornerRadius: VM.Radius.button, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: VM.Radius.button, style: .continuous).strokeBorder(VM.Palette.hairline))
            .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.4)
    }
}

extension View {
    /// カードの見た目(面の色 + 細い枠 + 角丸 18)
    func vmCard(padding: CGFloat = VM.Space.l) -> some View {
        self.padding(padding)
            .background(VM.Palette.surface, in: RoundedRectangle(cornerRadius: VM.Radius.card, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: VM.Radius.card, style: .continuous).strokeBorder(VM.Palette.hairline))
    }

    /// 画面全体の地の色
    func vmScreenBackground() -> some View {
        self.background(VM.Palette.background.ignoresSafeArea())
    }
}
