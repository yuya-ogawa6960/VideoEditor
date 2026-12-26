import SwiftUI

// =====================================================================
// 「アプリの見た目」を選ぶ所(見た目の中身は AppSkin.swift)。
// 設定のいちばん上(AppSkinSection)と、プロジェクト一覧の「その他」から開くシート(AppSkinSheet)で同じカードを使う。
// カードを押すとその場で変わる。開いている画面や、編集中の内容はそのまま。
// =====================================================================

/// 見た目のカードを 3 つ並べたもの。どのカードも、その見た目で描いた小さな画面を見せる
struct AppSkinPicker: View {
    @Environment(\.dynamicTypeSize) private var typeSize

    /// 変わるもの・変わらないものの説明(カードの下に出す)
    static var note: String {
        String(localized: "変わるのは、アプリの色・文字の形・ボタンの形だけです。字幕やテロップ、書き出す動画は変わりません。")
    }

    /// かわいいのカードは同梱のフォントで描く(まだ選んでいなくても使えるように、先に 1 回だけ登録する)
    private static let prepared: Void = BundledFonts.register(files: AppSkin.cute.fontFiles)

    init() { _ = Self.prepared }

    var body: some View {
        let current = VM.skin
        // 大きな文字の設定では縦に並べる
        let isLarge = typeSize.isAccessibilitySize
        let layout = isLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: VM.Space.m))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
        layout {
            ForEach(AppSkin.allCases) { skin in
                Button {
                    EditorHaptics.tap()
                    SkinChrome.change(to: skin)
                } label: {
                    AppSkinCard(skin: skin, isSelected: skin == current, isWide: isLarge)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(skin.name)
                .accessibilityAddTraits(skin == current ? .isSelected : [])
            }
        }
    }
}

private struct AppSkinCard: View {
    let skin: AppSkin
    let isSelected: Bool
    /// 見本の右に名前を置く(大きな文字の設定のとき)
    let isWide: Bool

    var body: some View {
        let layout = isWide
            ? AnyLayout(HStackLayout(spacing: VM.Space.m))
            : AnyLayout(VStackLayout(spacing: VM.Space.s))
        layout {
            AppSkinSample(skin: skin)
                .frame(maxWidth: isWide ? 110 : .infinity)
                .overlay {
                    RoundedRectangle(cornerRadius: AppSkinSample.corner, style: .continuous)
                        .strokeBorder(isSelected ? VM.Palette.accent : VM.Palette.ink.opacity(0.18), lineWidth: isSelected ? 2.5 : 1)
                }
                // 選んでいる印は、「流行りの作り方」などのカードと同じ丸いチェック
                .overlay(alignment: .bottomTrailing) {
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(VM.Palette.onAccent, VM.Palette.accent)
                            .padding(7)
                    }
                }
            // 幅の狭い画面でも、3 つの名前が同じ大きさで入る大きさ
            Text(skin.name)
                .font(VM.Font.label(.footnote))
                .foregroundStyle(VM.Palette.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, alignment: isWide ? .leading : .center)
        }
        .contentShape(Rectangle())
    }
}

/// その見た目で描いた小さな画面(題名・ステンドグラスのボタン・タイムライン)。文字の大きさの設定では変わらない
struct AppSkinSample: View {
    static let corner: CGFloat = 12

    let skin: AppSkin

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: "Video Mania")
                .font(titleFont)
                .foregroundStyle(skin.colors.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .frame(height: 16)
            FacetedBrandBackground(skin: skin)
                .frame(height: 24)
                .overlay {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .heavy))
                        .foregroundStyle(skin.colors.onGlass)
                }
            Canvas { [skin] context, size in
                Self.drawTimeline(skin, in: &context, size: size)
            }
            .frame(height: 46)
        }
        .padding(10)
        .background(SkinBackdrop(skin: skin))
        .clipShape(RoundedRectangle(cornerRadius: Self.corner, style: .continuous))
        // どの見た目を使っていても、このカードの中はその見た目の明るさで描く
        .environment(\.colorScheme, skin.colorScheme)
        .accessibilityHidden(true)
    }

    private var titleFont: Font {
        switch skin {
        case .standard: return .system(size: 13, weight: .bold)
        case .cool: return .system(size: 12, weight: .black).width(.expanded).italic()
        case .cute: return .custom(SkinFonts.puffy, fixedSize: 14)
        }
    }

    /// 動画・字幕・BGM の段と、再生位置の線
    private static func drawTimeline(_ skin: AppSkin, in context: inout GraphicsContext, size: CGSize) {
        let tracks = skin.tracks
        let corner = min(skin.radius.small * 0.4, 5)
        /// 段 1 本。blocks は、左端と右端(幅に対する割合)
        func row(_ y: CGFloat, _ height: CGFloat, _ color: Color, _ blocks: [(CGFloat, CGFloat)]) {
            for (from, to) in blocks {
                let rect = CGRect(x: size.width * from, y: y, width: size.width * (to - from), height: height)
                context.fill(Path(roundedRect: rect, cornerRadius: corner, style: .continuous), with: .color(color))
            }
        }
        row(0, 18, tracks.video, [(0, 0.44), (0.47, 1)])
        row(22, 10, tracks.caption, [(0.06, 0.34), (0.38, 0.72)])
        row(36, 10, tracks.audio, [(0, 0.86)])
        let line = CGRect(x: size.width * 0.52, y: -3, width: 2, height: size.height + 3)
        context.fill(Path(roundedRect: line, cornerRadius: 1), with: .color(tracks.playhead))
    }
}

/// 設定の「アプリの見た目」
struct AppSkinSection: View {
    var body: some View {
        Section {
            AppSkinPicker()
                .padding(.vertical, VM.Space.xs)
        } header: {
            Text("アプリの見た目")
        } footer: {
            Text(AppSkinPicker.note)
        }
    }
}

/// プロジェクト一覧の「その他」から開くシート。うしろの一覧の見た目も、押すとすぐ変わる
struct AppSkinSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: VM.Space.l) {
                Text("アプリの見た目")
                    .font(VM.Font.title)
                    .foregroundStyle(VM.Palette.textPrimary)
                AppSkinPicker()
                Text(AppSkinPicker.note)
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    dismiss()
                } label: {
                    Text("完了").frame(maxWidth: .infinity)
                }
                .buttonStyle(VMPrimaryButtonStyle(fullWidth: true))
            }
            .padding(.horizontal, VM.Space.l)
            .padding(.top, VM.Space.xl)
            .padding(.bottom, VM.Space.l)
        }
        .scrollBounceBehavior(.basedOnSize)
        // シートのつまみ。iPhone のつまみは、開いたまま見た目を変えると前の明るさの色で残る
        .overlay(alignment: .top) {
            Capsule()
                .fill(VM.Palette.ink.opacity(0.3))
                .frame(width: 36, height: 5)
                .padding(.top, 5)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.height(400)])
        .presentationDragIndicator(.hidden)
        .presentationBackground(VM.Palette.background)
        .presentationCornerRadius(VM.Radius.sheet)
        .vmScheme()
    }
}
