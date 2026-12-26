import SwiftUI

// =====================================================================
// 大事なボタン(新しいプロジェクト・書き出し・動画を追加)のステンドグラスと、アイコンの網点の色。
// アプリの見た目(AppSkin)で変わる色は VM.Palette から取る。
// =====================================================================

enum BrandStyle {
    /// 緑・青の数値(ステンドグラスの色の補間に使う)
    static let greenRGB: (Double, Double, Double) = (0.13, 0.58, 0.40)
    static let blueRGB: (Double, Double, Double) = (0.12, 0.42, 0.78)

    static let green = Color(red: greenRGB.0, green: greenRGB.1, blue: greenRGB.2)
    static let blue = Color(red: blueRGB.0, green: blueRGB.1, blue: blueRGB.2)
    static let orange = Color(red: 0.86, green: 0.47, blue: 0.13)
    static let pink = Color(red: 0.76, green: 0.19, blue: 0.33)
    /// 紺(アイコンの背景)
    static let navy = Color(red: 0.063, green: 0.102, blue: 0.2)
    /// 進み具合の棒・番号の丸(白い数字をのせる)
    static var progress: Color { VM.skin == .standard ? blue : VM.Palette.accentDeep }

    /// 白い文字をのせる帯(テレプロンプターの選んでいるボタンなど)
    static var gradient: LinearGradient {
        let colors: [Color]
        switch VM.skin {
        case .standard: colors = [green, blue]
        case .cool: colors = [Color(red: 0.06, green: 0.36, blue: 0.80), Color(red: 0.36, green: 0.28, blue: 0.86)]
        case .cute: colors = [Color(red: 0.82, green: 0.20, blue: 0.46), Color(red: 0.58, green: 0.32, blue: 0.80)]
        }
        return LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)
    }
}

// MARK: - 角丸・面の色・選んでいる印(アプリ全体でそろえる)

extension BrandStyle {
    enum Radius {
        /// チップ・小さいボタン
        static var chip: CGFloat { VM.Radius.small }
        /// カード・見本タイル・パネル内の箱
        static var card: CGFloat { VM.Radius.card }
        /// 大きい面
        static var sheet: CGFloat { VM.Radius.sheet }
    }

    /// カードやチップの面
    static var surface: Color { VM.Palette.surface }
    /// 押せる面・強めの面
    static var surfaceStrong: Color { VM.Palette.surfaceRaised }
}

extension View {
    /// 選んでいるものの印をアプリ全体でそろえる(差し色の 2pt の枠)
    func brandSelected(_ isSelected: Bool, cornerRadius: CGFloat = BrandStyle.Radius.card) -> some View {
        overlay {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(VM.Palette.accent, lineWidth: 2)
                .opacity(isSelected ? 1 : 0)
                // アニメーションは枠だけにかける(中の文字の太さなどまで動かさない)
                .animation(.easeOut(duration: 0.15), value: isSelected)
                .allowsHitTesting(false)
        }
    }
}

/// ステンドグラス塗りのボタン(書き出しなど)
struct BrandProminentButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    /// 見た目を変えたときに描き直す
    @Environment(\.appSkin) private var skin

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(VM.Palette.onGlass)
            .padding(.vertical, 6)
            .background(FacetedBrandBackground())
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.4)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
    }
}

/// 角を階段状に欠いた四角(アイコンの網点のドットのような、カクカクした形)
struct PixelCornerShape: Shape {
    /// 1 段の大きさ(pt)
    var step: CGFloat = 3
    /// 段の数
    var steps: Int = 2

    func path(in rect: CGRect) -> Path {
        let s = min(step, rect.width / CGFloat(steps * 2 + 1), rect.height / CGFloat(steps * 2 + 1))
        let n = max(1, steps)
        var p = Path()
        // 上の辺(左上の階段の終わりから右上の階段の始まりまで)
        p.move(to: CGPoint(x: rect.minX + s * CGFloat(n), y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX - s * CGFloat(n), y: rect.minY))
        // 右上: 下へ → 右へ を繰り返す
        for i in 0..<n {
            let x = rect.maxX - s * CGFloat(n - i)
            let y = rect.minY + s * CGFloat(i)
            p.addLine(to: CGPoint(x: x, y: y + s))
            p.addLine(to: CGPoint(x: x + s, y: y + s))
        }
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - s * CGFloat(n)))
        // 右下: 左へ → 下へ
        for i in 0..<n {
            let x = rect.maxX - s * CGFloat(i)
            let y = rect.maxY - s * CGFloat(n - i)
            p.addLine(to: CGPoint(x: x - s, y: y))
            p.addLine(to: CGPoint(x: x - s, y: y + s))
        }
        p.addLine(to: CGPoint(x: rect.minX + s * CGFloat(n), y: rect.maxY))
        // 左下: 上へ → 左へ
        for i in 0..<n {
            let x = rect.minX + s * CGFloat(n - i)
            let y = rect.maxY - s * CGFloat(i)
            p.addLine(to: CGPoint(x: x, y: y - s))
            p.addLine(to: CGPoint(x: x - s, y: y - s))
        }
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + s * CGFloat(n)))
        // 左上: 右へ → 上へ
        for i in 0..<n {
            let x = rect.minX + s * CGFloat(i)
            let y = rect.minY + s * CGFloat(n - i)
            p.addLine(to: CGPoint(x: x + s, y: y))
            p.addLine(to: CGPoint(x: x + s, y: y - s))
        }
        p.closeSubpath()
        return p
    }
}

/// 角を斜めに切り落とした多角形(四隅の切り方を少しずつ変えて、カット面のある石のような形にする)
struct ChamferedShape: Shape {
    /// 切り落とす大きさ(高さに対する比率)。左上・右上・右下・左下
    var cuts: (CGFloat, CGFloat, CGFloat, CGFloat) = (0.42, 0.26, 0.36, 0.22)

    func path(in rect: CGRect) -> Path {
        let h = rect.height
        let limit = min(rect.width, rect.height) / 2
        let tl = min(h * cuts.0, limit)
        let tr = min(h * cuts.1, limit)
        let br = min(h * cuts.2, limit)
        let bl = min(h * cuts.3, limit)
        var p = Path()
        p.move(to: CGPoint(x: rect.minX + tl, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX - tr, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + tr))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - br))
        p.addLine(to: CGPoint(x: rect.maxX - br, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX + bl, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - bl))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + tl))
        p.closeSubpath()
        return p
    }
}

/// 八角形のボタン背景: 四隅を同じだけ斜めに切り落とした八角形を、中心から各辺への 8 枚の面に分け、
/// 面ごとに明るさを変えて立体に見せる(左上から光)。色は左のオレンジから右のピンクへ
struct PolygonOutlineShape: Shape {
    /// 切り落とす大きさ(高さに対する比率)
    var cut: CGFloat = 0.3

    static func vertices(in rect: CGRect, cut: CGFloat) -> [CGPoint] {
        let c = min(rect.height * cut, rect.width / 2)
        return [
            CGPoint(x: rect.minX + c, y: rect.minY), CGPoint(x: rect.maxX - c, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.minY + c), CGPoint(x: rect.maxX, y: rect.maxY - c),
            CGPoint(x: rect.maxX - c, y: rect.maxY), CGPoint(x: rect.minX + c, y: rect.maxY),
            CGPoint(x: rect.minX, y: rect.maxY - c), CGPoint(x: rect.minX, y: rect.minY + c)
        ]
    }

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let v = Self.vertices(in: rect, cut: cut)
        p.move(to: v[0])
        for point in v.dropFirst() { p.addLine(to: point) }
        p.closeSubpath()
        return p
    }
}

/// ステンドグラス風の角丸四角のボタン背景(書き出し・新しいプロジェクトなど)。
/// 四角の中を、3 つの中心から放射状に伸びる線で三角形のガラスに分け、ガラスごとに明るさを変える
/// (メルボルンのトラムの側面のような模様)。色と形はアプリの見た目(AppSkin)で変わる
struct FacetedBrandBackground: View {
    /// true: 2 番目のボタン用の落ち着いたガラス
    var dark = false
    /// nil なら、いま選んでいる見た目
    var skin: AppSkin?

    /// 放射の中心(正規化座標、左から右)
    private static let hubs: [CGPoint] = [CGPoint(x: 0.22, y: 0.76), CGPoint(x: 0.5, y: 0.22), CGPoint(x: 0.78, y: 0.8)]
    /// ガラスごとの明るさ(明暗を交互に)
    private static let shades: [Double] = [1.18, 0.82, 1.06, 0.9, 1.22, 0.78, 1.0, 0.88, 1.14, 0.8, 1.1, 0.86, 1.2, 0.84, 1.04, 0.92]

    //     // オーナー希望(2026-12-23): ステンドグラス模様は残し、色だけコーラル系に
    var body: some View {
        let current = skin ?? VM.skin
        let glass = current.glass
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size)
            let corners = [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                           CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)]
            // 外周の点(上と下の長い辺は 4 つに分けて、放射の線を増やす)
            var perimeter: [CGPoint] = []
            for i in 0..<corners.count {
                let a = corners[i]
                let b = corners[(i + 1) % corners.count]
                perimeter.append(a)
                if abs(a.y - b.y) < 0.5 {
                    for j in 1..<4 {
                        let t = CGFloat(j) / 4
                        perimeter.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
                    }
                }
            }
            let hubs: [CGPoint] = Self.hubs.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
            func nearest(_ p: CGPoint) -> Int {
                var best = 0
                var distance = CGFloat.greatestFiniteMagnitude
                for (k, h) in hubs.enumerated() where abs(h.x - p.x) < distance {
                    distance = abs(h.x - p.x)
                    best = k
                }
                return best
            }
            var faces: [[CGPoint]] = []
            let n = perimeter.count
            for i in 0..<n {
                let a = perimeter[i]
                let b = perimeter[(i + 1) % n]
                let c = perimeter[(i + 2) % n]
                let k = nearest(CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2))
                faces.append([a, b, hubs[k]])
                let next = nearest(CGPoint(x: (b.x + c.x) / 2, y: (b.y + c.y) / 2))
                if next != k {
                    for j in min(k, next)..<max(k, next) {
                        faces.append([b, hubs[j], hubs[j + 1]])
                    }
                }
            }
            // ガラス
            for (index, face) in faces.enumerated() {
                let path = Self.triangle(face)
                let cx = Double((face[0].x + face[1].x + face[2].x) / 3 / max(size.width, 1))
                context.fill(path, with: .color(Self.color(x: cx, shade: Self.shades[index % Self.shades.count], glass: glass, quiet: dark)))
            }
        }
        .clipShape(current.buttonShape)
    }

    private static func triangle(_ points: [CGPoint]) -> Path {
        var path = Path()
        path.move(to: points[0])
        path.addLine(to: points[1])
        path.addLine(to: points[2])
        path.closeSubpath()
        return path
    }

    /// 左から右へ色を変え、ガラスごとの明暗(shades)を見た目に合わせた強さで付ける
    private static func color(x: Double, shade: Double, glass: SkinGlass, quiet: Bool) -> Color {
        let a = quiet ? glass.quietFrom : glass.from
        let b = quiet ? glass.quietTo : glass.to
        let light = 1 + (shade - 1) * (quiet ? glass.quietDepth : glass.depth)
        let t = min(max(x, 0), 1)
        func channel(_ from: Double, _ to: Double) -> Double {
            min(max((from + (to - from) * t) * light, 0), 1)
        }
        return Color(red: channel(a.red, b.red), green: channel(a.green, b.green), blue: channel(a.blue, b.blue))
    }
}
