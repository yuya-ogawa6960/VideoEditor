import SwiftUI

// =====================================================================
// おまかせ編集の「流行りの作り方」(中身は TrendStyle、仕上げは TrendFinisher)
//   カードを押して選ぶ → できあがりの説明・最初に出す文字・字幕の入り切りが下に出る。選ばなくても作れる
// =====================================================================

struct TrendStylePicker: View {
    @Binding var pick: TrendPick
    let captionWork: TrendFinisher.CaptionWork
    /// 作り直すと、手で直した所が消えるか
    let restarts: Bool
    /// 選んで、説明が下に開いたとき
    var onOpen: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: VM.Space.m) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: VM.Space.m) {
                        AutoEditAutoStyleCard(isSelected: pick.style == nil) { choose(nil) }
                        ForEach(TrendStyle.allCases) { style in
                            TrendStyleCard(style: style, isSelected: pick.style == style) { choose(style) }
                                .id(style)
                        }
                    }
                    .padding(.vertical, 6)
                    .padding(.horizontal, 2)
                }
                // 前に選んだカードが右に隠れていると、何を選んだのか分からない
                .onAppear {
                    if let style = pick.style { proxy.scrollTo(style, anchor: .center) }
                }
                .onChange(of: pick.style) { _, style in
                    guard let style else { return }
                    withAnimation { proxy.scrollTo(style, anchor: .center) }
                }
            }
            if let style = pick.style {
                TrendStyleOptions(style: style, pick: $pick, captionWork: captionWork)
            }
            if restarts {
                Text("手で直した所は、作り直しになります。")
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func choose(_ style: TrendStyle?) {
        let opens = pick.style == nil && style != nil
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { pick.style = style }
        UISelectionFeedbackGenerator().selectionChanged()
        if opens { onOpen() }
    }
}

/// 選んだ作り方といっしょに決めること(どんな作り方かは、カードの一言だけにする)
private struct TrendStyleOptions: View {
    let style: TrendStyle
    @Binding var pick: TrendPick
    let captionWork: TrendFinisher.CaptionWork

    @FocusState private var isTyping: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: VM.Space.l) {
            titleField
            // 滑る動画には、無い字幕は作らない(TrendPick.makesCaptions)
            if captionWork == .align || (captionWork == .make && style.board == nil) { captionSwitch }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .vmCard()
    }

    private var titleField: some View {
        VStack(alignment: .leading, spacing: VM.Space.s) {
            Text("最初に出す文字")
                .font(VM.Font.caption.weight(.semibold))
                .foregroundStyle(VM.Palette.textPrimary)
            TextField(style.titleExample, text: $pick.title)
                .focused($isTyping)
                .submitLabel(.done)
                .font(VM.Font.body)
                .foregroundStyle(VM.Palette.textPrimary)
                .padding(VM.Space.m)
                .background(VM.Palette.surfaceRaised, in: RoundedRectangle(cornerRadius: VM.Radius.button, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: VM.Radius.button, style: .continuous)
                    .strokeBorder(isTyping ? VM.Palette.accent : VM.Palette.hairline))
                .accessibilityLabel(Text("最初に出す文字"))
                .onChange(of: pick.title) { _, value in
                    if value.count > TrendPick.maxTitle { pick.title = String(value.prefix(TrendPick.maxTitle)) }
                }
        }
    }

    private var captionSwitch: some View {
        Toggle(captionWork == .make ? "話した言葉を字幕にする" : "字幕の見た目もそろえる", isOn: $pick.captions)
            .font(VM.Font.body)
            .foregroundStyle(VM.Palette.textPrimary)
            .tint(VM.Palette.accent)
    }
}

/// 「こだわり設定」で、スタイルの代わりに出す説明
struct TrendStyleNote: View {
    let style: TrendStyle

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("スタイル", systemImage: "paintpalette.fill")
                .font(VM.Font.heading)
                .foregroundStyle(VM.Palette.textPrimary)
            VStack(alignment: .leading, spacing: VM.Space.xs) {
                Text("流行りの作り方「\(style.name)」")
                    .font(VM.Font.body.weight(.semibold))
                    .foregroundStyle(VM.Palette.textPrimary)
                Text("「＋」の「流行りの作り方」で変えられます。")
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .vmCard(padding: VM.Space.m)
        }
    }
}

/// 作り方のカード(見本 + 名前 + 一言)
private struct TrendStyleCard: View {
    let style: TrendStyle
    let isSelected: Bool
    let action: () -> Void

    private static let width: CGFloat = 104

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                TrendStylePreview(style: style)
                    .frame(width: Self.width, height: 138)
                    .clipShape(RoundedRectangle(cornerRadius: VM.Radius.card, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: VM.Radius.card, style: .continuous)
                            .strokeBorder(isSelected ? VM.Palette.accent : VM.Palette.hairline,
                                          lineWidth: isSelected ? 3 : 1)
                    )
                    .overlay(alignment: .topTrailing) {
                        if isSelected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(VM.Font.title)
                                .foregroundStyle(VM.Palette.onAccent, VM.Palette.accent)
                                .padding(6)
                        }
                    }
                Text(style.name)
                    .font(VM.Font.caption.weight(.semibold))
                    .foregroundStyle(VM.Palette.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(style.tagline)
                    .font(VM.Font.toolLabel)
                    .foregroundStyle(VM.Palette.textSecondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: Self.width, alignment: .leading)
            .scaleEffect(isSelected ? 1 : 0.94)
            .opacity(isSelected ? 1 : VM.unselectedCardOpacity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// カードの絵(実際に付く字幕の見た目に合わせてある)
struct TrendStylePreview: View {
    let style: TrendStyle

    var body: some View {
        ZStack {
            switch style {
            case .miniVlog: miniVlog
            case .outing: outing
            case .cafe: cafe
            case .poko: poko
            case .pets: pets
            case .skate: skate
            case .snow: snow
            }
        }
        .accessibilityHidden(true)
    }

    // MARK: それぞれの絵

    /// 短い場面が次々に替わる様子(3 つの場面を縦に積む) + 真ん中の小さな白い丸文字
    private var miniVlog: some View {
        ZStack {
            VStack(spacing: 2) {
                scene("cup.and.saucer.fill", [Color(red: 0.93, green: 0.80, blue: 0.66), Color(red: 0.84, green: 0.66, blue: 0.52)])
                scene("book.fill", [Color(red: 0.72, green: 0.80, blue: 0.86), Color(red: 0.53, green: 0.65, blue: 0.75)])
                scene("leaf.fill", [Color(red: 0.77, green: 0.85, blue: 0.70), Color(red: 0.57, green: 0.70, blue: 0.52)])
            }
            Text("朝のコーヒー")
                .font(.custom("ZenMaruGothic-Bold", fixedSize: 11))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.7), radius: 1.5)
        }
    }

    private func scene(_ symbol: String, _ colors: [Color]) -> some View {
        LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom)
            .overlay(alignment: .trailing) {
                Image(systemName: symbol)
                    .font(.system(size: 20))
                    .foregroundStyle(.white.opacity(0.55))
                    .padding(.trailing, 10)
            }
    }

    /// 夕焼けの海 + 下にすっきりした白い文字
    private var outing: some View {
        ZStack {
            VStack(spacing: 0) {
                LinearGradient(colors: [Color(red: 0.36, green: 0.62, blue: 0.86), Color(red: 0.98, green: 0.78, blue: 0.58)],
                               startPoint: .top, endPoint: .bottom)
                    .overlay(alignment: .bottom) {
                        Circle()
                            .fill(Color(red: 1, green: 0.93, blue: 0.76))
                            .frame(width: 34, height: 34)
                            .offset(y: 12)
                    }
                    .clipped()
                LinearGradient(colors: [Color(red: 0.24, green: 0.55, blue: 0.70), Color(red: 0.12, green: 0.35, blue: 0.52)],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: 56)
            }
            VStack {
                Spacer()
                Text("海まで来たよ")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.6), radius: 1.5)
                    .padding(.bottom, 16)
            }
        }
    }

    /// お皿 + 太い文字
    private var cafe: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.80, green: 0.56, blue: 0.34), Color(red: 0.45, green: 0.27, blue: 0.16)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle()
                .fill(Color(red: 0.98, green: 0.96, blue: 0.92))
                .frame(width: 78, height: 78)
                .overlay {
                    Circle().strokeBorder(Color(red: 0.87, green: 0.82, blue: 0.75), lineWidth: 3).padding(8)
                }
                .overlay {
                    Image(systemName: "birthday.cake.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(Color(red: 0.93, green: 0.42, blue: 0.45))
                }
                .offset(y: -12)
            VStack {
                Spacer()
                edged("ふわふわ!", font: "DelaGothicOne-Regular", size: 15, fill: .white, edge: .black, width: 1.4)
                    .padding(.bottom, 14)
            }
        }
    }

    /// 泡 + ぷっくりした文字
    private var poko: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 1.0, green: 0.86, blue: 0.92), Color(red: 0.80, green: 0.91, blue: 1.0)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            bubble(26, x: -30, y: -44)
            bubble(14, x: 28, y: -50)
            bubble(18, x: 34, y: -14)
            bubble(12, x: -38, y: 14)
            bubble(30, x: 24, y: 44)
            bubble(16, x: -22, y: 50)
            edged("ぽこっ", font: PuffyCaption.fontName, size: 25, fill: .white, edge: Color(red: 1.0, green: 0.49, blue: 0.72), width: 2)
                .shadow(color: Color(red: 1.0, green: 0.49, blue: 0.72).opacity(0.8), radius: 4)
        }
    }

    private func bubble(_ size: CGFloat, x: CGFloat, y: CGFloat) -> some View {
        Circle()
            .fill(.white.opacity(0.35))
            .overlay { Circle().strokeBorder(.white.opacity(0.9), lineWidth: 1.5) }
            .overlay(alignment: .topLeading) {
                Circle().fill(.white).frame(width: size * 0.2, height: size * 0.2).offset(x: size * 0.2, y: size * 0.2)
            }
            .frame(width: size, height: size)
            .offset(x: x, y: y)
    }

    /// 猫 + 茶色のふちの丸い文字
    private var pets: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.99, green: 0.93, blue: 0.80), Color(red: 0.93, green: 0.80, blue: 0.62)],
                           startPoint: .top, endPoint: .bottom)
            Image(systemName: "cat.fill")
                .font(.system(size: 50))
                .foregroundStyle(Color(red: 0.62, green: 0.44, blue: 0.30))
                .offset(y: -14)
            VStack {
                Spacer()
                edged("ねむいにゃ", font: "MochiyPopOne-Regular", size: 14, fill: .white,
                      edge: Color(red: 0.55, green: 0.37, blue: 0.24), width: 1.6)
                    .padding(.bottom, 14)
            }
        }
    }

    /// 夜の街の段差 + 太い白文字(昔のビデオのように、四すみが丸く暗い)
    private var skate: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.17, green: 0.20, blue: 0.30), Color(red: 0.52, green: 0.46, blue: 0.47)],
                           startPoint: .top, endPoint: .bottom)
            Circle()
                .fill(Color(red: 1, green: 0.86, blue: 0.58))
                .frame(width: 30, height: 30)
                .blur(radius: 9)
                .offset(x: 32, y: -16)
            VStack(spacing: 0) {
                Spacer()
                Rectangle().fill(Color(red: 0.80, green: 0.77, blue: 0.74)).frame(height: 3)
                Rectangle().fill(Color(red: 0.34, green: 0.33, blue: 0.36)).frame(height: 30)
            }
            Image(systemName: Self.symbol("figure.skateboarding", or: "skateboard.fill"))
                .font(.system(size: 50))
                .foregroundStyle(.white)
                .offset(y: 14)
            RadialGradient(colors: [.clear, .black.opacity(0.9)], center: .center, startRadius: 60, endRadius: 88)
            VStack {
                Text("ラスト1本")
                    .font(.custom("DelaGothicOne-Regular", fixedSize: 16))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .padding(.horizontal, 8)
                    .padding(.top, 20)
                Spacer()
            }
        }
    }

    /// 青い空と雪の斜面 + すっきりした白い文字
    private var snow: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.10, green: 0.38, blue: 0.78), Color(red: 0.60, green: 0.81, blue: 0.97)],
                           startPoint: .top, endPoint: .bottom)
            TrendSnowHill(peak: 0.46, shoulder: 0.70)
                .fill(Color(red: 0.80, green: 0.89, blue: 0.97))
            TrendSnowHill(peak: 0.88, shoulder: 0.66)
                .fill(.white)
            Image(systemName: Self.symbol("figure.snowboarding", or: "snowboard.fill"))
                .font(.system(size: 48))
                .foregroundStyle(Color(red: 0.10, green: 0.18, blue: 0.34))
                .offset(y: 6)
            VStack {
                Text("最高の1本")
                    .font(.system(size: 12, weight: .semibold))
                    .tracking(1.5)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .shadow(color: .black.opacity(0.4), radius: 1.5)
                    .padding(.horizontal, 8)
                    .padding(.top, 22)
                Spacer()
            }
        }
    }

    /// この iOS に無い絵のときは、もう一つの絵にする
    private static func symbol(_ name: String, or other: String) -> String {
        UIImage(systemName: name) == nil ? other : name
    }

    /// ふちの付いた文字(8 方向に影を置く)
    private func edged(_ text: LocalizedStringKey, font: String, size: CGFloat, fill: Color, edge: Color, width: CGFloat) -> some View {
        ZStack {
            ForEach(0..<8, id: \.self) { i in
                let angle = Double(i) * .pi / 4
                Text(text)
                    .foregroundStyle(edge)
                    .offset(x: cos(angle) * width, y: sin(angle) * width)
            }
            Text(text).foregroundStyle(fill)
        }
        .font(.custom(font, fixedSize: size))
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .padding(.horizontal, 6)
    }
}

/// カードの絵の、雪の斜面(左から右へ下る)。peak・shoulder: 左端と右端の高さ(上からの割合)
private struct TrendSnowHill: Shape {
    let peak: CGFloat
    let shoulder: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY + rect.height * peak))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY + rect.height * shoulder),
                          control: CGPoint(x: rect.midX, y: rect.minY + rect.height * (max(peak, shoulder) + 0.04)))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}
