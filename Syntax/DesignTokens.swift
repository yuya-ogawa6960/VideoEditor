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
        private static var values: SkinValues { VM.skin.values }

        /// 画面全体の地
        static var background: Color { values.colors.background }
        /// カード・パネルの面
        static var surface: Color { values.colors.surface }
        /// 浮き上がった面(シート・メニュー・選んでいる行)
        static var surfaceRaised: Color { values.colors.surfaceRaised }
        /// 編集画面の下から出るパネルの地と、その中のカードの面
        static var panel: Color { values.colors.panel }
        static var panelCard: Color { values.colors.panelCard }
        /// プレビューのまわり(映像の色を正しく見るため、色味のない黒。どの見た目でも同じ)
        static let preview = Color.black
        /// カードの細い境界線
        static var hairline: Color { values.colors.hairline }

        /// 差し色(標準の見た目はコーラル)。主な操作・選んでいる印に 1 色だけ使う
        static var accent: Color { values.colors.accent }
        /// 差し色の淡い面(選んでいるツールの背景など)
        static var accentSoft: Color { values.colors.accentSoft }
        /// 差し色で塗ったボタンの上の文字
        static var onAccent: Color { values.colors.onAccent }
        /// 白い文字をのせる、濃いめの差し色の面
        static var accentDeep: Color { values.colors.accentDeep }
        /// 濃いめの差し色の文字・アイコン・線
        static var accentInk: Color { values.colors.accentInk }
        /// ステンドグラスのボタンの上の文字(主なボタン・2 番目のボタン)
        static var onGlass: Color { values.colors.onGlass }
        static var onQuietGlass: Color { values.colors.onQuietGlass }

        /// ロボットの色(ミント)。ロボット・おまかせ編集・処理中の飾りだけに使う
        static var robot: Color { values.colors.robot }
        static var robotSoft: Color { values.colors.robotSoft }

        /// 文字
        static var textPrimary: Color { values.colors.textPrimary }
        static var textSecondary: Color { values.colors.textSecondary }
        static var textDisabled: Color { values.colors.textDisabled }

        /// 地の上でいちばん強い色(暗い見た目では白)。文字・アイコン・選んでいる輪に使う
        static var ink: Color { values.colors.ink }
        /// うすくして(opacity 0.06〜0.16)、押せる所の面に使う色
        static var wash: Color { values.colors.wash }
        /// ink で塗った面(選んでいるチップなど)の上の文字
        static var onInk: Color { values.colors.onInk }
        /// スライダー・くるくるの色
        static var control: Color { values.colors.control }
        /// パネルやツールバーの下に敷く、いちばん奥の色
        static var base: Color { values.colors.base }
        /// サムネイルがまだ無い所
        static var placeholder: Color { values.colors.placeholder }
        /// 差し色の帯・札の上の小さな文字
        static var onAccentLabel: Color { values.colors.onAccentLabel }
        /// 浮いているもの(お知らせ・持ち上げたクリップなど)の影。strength は標準の見た目の濃さ
        static func shadow(_ strength: Double) -> Color { values.colors.shadow.opacity(strength) }
        /// 画面の上に重ねて出す小さなカードの面(標準の見た目はすりガラス)
        static var floating: AnyShapeStyle {
            VM.skin == .standard ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(values.colors.surface)
        }

        /// 画面の下に固定した帯(標準の見た目は iPhone のバーと同じすりガラス)
        static var bar: AnyShapeStyle {
            VM.skin == .standard ? AnyShapeStyle(.bar) : AnyShapeStyle(values.colors.background)
        }

        /// 状態
        static var success: Color { values.colors.success }
        static var warning: Color { values.colors.warning }
        static var danger: Color { values.colors.danger }
    }

    /// タイムラインの段の色(種類ごとに 1 色。選んでいる印は差し色の枠)
    enum Track {
        private static var values: SkinValues { VM.skin.values }

        static var video: Color { values.tracks.video }
        static var audio: Color { values.tracks.audio }
        static var caption: Color { values.tracks.caption }
        static var text: Color { values.tracks.text }
        static var overlay: Color { values.tracks.overlay }
        static var narration: Color { values.tracks.narration }
        static var splitAudio: Color { values.tracks.splitAudio }
        static var linkedAudio: Color { values.tracks.linkedAudio }
        static var drawing: Color { values.tracks.drawing }
        static var effect: Color { values.tracks.effect }
        /// 濃い段(音声・重ね・ナレーション・手書き)の上の文字と波形
        static var onStrong: Color { values.tracks.onStrong }
        /// うすい段(字幕・テキスト)の上の文字
        static var onSoft: Color { values.tracks.onSoft }
        static var selection: Color { Palette.accent }
        /// 選んでいる字幕・テキスト・音声のふち
        static var selectedEdge: Color { values.tracks.selectedEdge }
        static var playhead: Color { values.tracks.playhead }
        /// 段の左端に浮かべる小さな札
        static var chip: Color { values.tracks.chip }
        static var chipInk: Color { values.tracks.chipInk }
        /// 札の濃さ。opacity は標準の見た目の濃さ(透かすと読めない見た目では、透かさない)
        static func chipOpacity(_ opacity: Double) -> Double { values.tracks.chipFades ? opacity : 1 }
        /// ドラッグ中に吸い付いた所の線
        static var snapGuide: Color { values.tracks.snapGuide }
        /// 段の文字の影
        static func labelShadow(_ opacity: Double) -> Color { Color.black.opacity(opacity * values.tracks.labelShade) }
    }

    // MARK: 文字(Dynamic Type に合わせて大きさが変わる組み合わせだけを使う)

    enum Font {
        private static var values: SkinValues { VM.skin.values }

        static var largeTitle: SwiftUI.Font { values.fonts.largeTitle }
        static var title: SwiftUI.Font { values.fonts.title }
        static var heading: SwiftUI.Font { values.fonts.heading }
        static var body: SwiftUI.Font { values.fonts.body }
        static var caption: SwiftUI.Font { values.fonts.caption }
        /// 画面の中の、少し小さい題名
        static var subtitle: SwiftUI.Font { values.fonts.subtitle }
        /// 編集画面の下から出るパネルの題名
        static var panelTitle: SwiftUI.Font { values.fonts.panelTitle }
        /// 編集画面の上の「書き出し」など、小さめのボタンの文字
        static var smallButton: SwiftUI.Font { values.fonts.smallButton }
        /// ツールバーのボタン名(小さくても読める太さ)
        static var toolLabel: SwiftUI.Font { values.fonts.toolLabel }
        /// 時刻・長さ(桁がずれないよう等幅数字)
        static var time: SwiftUI.Font { values.fonts.time }
        /// 編集画面の小さなボタン
        static var pill: SwiftUI.Font { values.fonts.pill }
        /// 編集画面の、大きさを決めてある小さな文字(ツールの名前・チップなど)
        static func fixed(_ size: CGFloat, weight: SwiftUI.Font.Weight = .regular) -> SwiftUI.Font {
            values.fonts.fixed(size, weight: weight)
        }
        /// 太さを付けた小さめの文字(ボタンや項目の名前)
        static func label(_ style: SwiftUI.Font.TextStyle, _ weight: SwiftUI.Font.Weight = .semibold) -> SwiftUI.Font {
            values.fonts.label(style, weight)
        }
    }

    // MARK: 角丸・余白

    enum Radius {
        static var small: CGFloat { VM.skin.radius.small }
        static var button: CGFloat { VM.skin.radius.button }
        static var card: CGFloat { VM.skin.radius.card }
        static var sheet: CGFloat { VM.skin.radius.sheet }

        /// 決まりの 4 つに当てはまらない角丸。標準の見た目では value のまま、ほかの見た目では形に合わせて寄せる
        static func adjusted(_ value: CGFloat) -> CGFloat {
            switch VM.skin {
            case .standard: return value
            case .cool: return min(value, card)
            case .cute: return max(value, 16)
            }
        }
    }

    /// 選んでいないカードの濃さ。地に柄のある見た目では、柄が透けないようにうすくしない
    static var unselectedCardOpacity: Double { VM.skin == .cute ? 1 : 0.8 }

    /// 小さなボタン・札の形(かっこいいは角ばった形、ほかは両端が丸い形)
    static var pill: SkinButtonShape { VM.skin.pillShape }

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
            .overlay(VM.skin.buttonShape.strokeBorder(VM.skin.glass.quietLine))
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
