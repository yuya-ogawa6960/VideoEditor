import SwiftUI

// =====================================================================
// 名前テロップ(名前と肩書き / 場所・日付)とロゴ・透かしを、プレビューのドラッグで好きな場所に置く。
//   名前テロップの編集パネル、または「ロゴ・透かし」のパネルを開いている間だけ働く。
//   前は、名前テロップは左下か左上、ロゴは四隅からしか選べなかった。
// 書く先は LowerThird.offsetX / offsetY と WatermarkSettings.offsetX / offsetY(基本の場所からのずれ。映像の幅・高さに対する割合)。
// 動かしている間は合成を作り直さず(player.beginInteraction)、点線の枠だけを指に付いてこさせる。指を離すと映像に入る。
// 枠の場所は描画と同じ計算(DocumentaryRenderer.placedLowerThird / WatermarkRenderer.placedMark)から出す。
// 座標: このモディファイアはプレビューの置き場所いっぱいに広がり、映像(作品の縦横比でアスペクトフィット)はその中央
// =====================================================================

/// プレビューのドラッグで動かす相手
enum PreviewTelopTarget: Equatable {
    case lowerThird(UUID)
    case watermark
}

extension View {
    /// 名前テロップ・ロゴのパネルを開いている間、プレビューのドラッグで置き場所を動かせるようにする
    func telopDragGesture(project: EditorProject, player: PlayerController, target: PreviewTelopTarget?) -> some View {
        modifier(TelopDragModifier(project: project, player: player, target: target))
    }
}

struct TelopDragModifier: ViewModifier {
    let project: EditorProject
    let player: PlayerController
    /// 動かす相手(nil なら何もしない)
    let target: PreviewTelopTarget?

    /// ドラッグを始めたときのずれ(映像の幅・高さに対する割合)。nil なら動かしていない
    @State private var startOffset: CGSize? = nil
    @GestureState private var gestureLive = false

    func body(content: Content) -> some View {
        GeometryReader { geo in
            let size = geo.size
            let canvas = ClipFramingMath.canvasRect(in: size, canvasAspect: canvasAspect)
            ZStack {
                content
                if let target, let rect = previewRect(target, canvas: canvas) {
                    RoundedRectangle(cornerRadius: 3)
                        .stroke(Color.white.opacity(0.9), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                        .shadow(color: Color.black.opacity(0.5), radius: 1)
                        .frame(width: max(rect.width, 12), height: max(rect.height, 12))
                        .position(x: rect.midX, y: rect.midY)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
            .simultaneousGesture(dragGesture(canvas: canvas).updating($gestureLive) { _, state, _ in
                state = true
            }, including: target != nil ? .all : .subviews)
        }
        .onChange(of: gestureLive) { _, live in
            // キャンセルで onEnded が来ないときも、合成の作り直しの停止を必ず解く
            if !live { finish() }
        }
        .onChange(of: target) { _, _ in finish() }
        .onDisappear { finish() }
    }

    // MARK: - 座標

    private var canvasAspect: Double {
        let size = player.renderSize
        guard size.width > 0, size.height > 0 else { return 9.0 / 16.0 }
        return Double(size.width / size.height)
    }

    /// 相手の絵が置かれる場所(合成のピクセル。CoreImage の座標 = 左下が原点)。offset を渡すと、そのずれで置いた場所
    private func pixelRect(_ target: PreviewTelopTarget, offset: CGSize?) -> CGRect? {
        let render = player.renderSize
        guard render.width > 0, render.height > 0 else { return nil }
        switch target {
        case .lowerThird(let id):
            // 再生位置にそのテロップが出ていないときは、枠を出さず、動かせもしない(何も無い所の枠だけを動かすことになるため)
            guard var item = project.lowerThirds.first(where: { $0.id == id }),
                  startOffset != nil || (player.currentTime >= item.start && player.currentTime < item.end) else { return nil }
            if let offset {
                item.offsetX = Double(offset.width)
                item.offsetY = Double(offset.height)
            }
            // 映っている場所(offset なし)は、描画と同じく、同じ時間に出るほかのテロップと重ならない所。
            // ずれを指定したとき(基準の場所を出すとき)は、ほかのテロップを見ない基本の場所から測る
            // (動かし始めた瞬間に、重ならないようずらしてあった分だけ飛ばないように)
            let others: [LowerThird] = offset == nil ? project.lowerThirds : []
            guard let placed = DocumentaryRenderer.placedLowerThird(item, canvasSize: render,
                                                                    style: project.documentary,
                                                                    among: others) else { return nil }
            let extent = placed.image.extent
            guard !extent.isInfinite, !extent.isEmpty else { return nil }
            // 絵のまわりの余白を除いた、文字の部分
            let inset = min(placed.padding, min(extent.width, extent.height) / 2 - 1)
            return extent.insetBy(dx: max(0, inset), dy: max(0, inset))
        case .watermark:
            var settings = project.watermark
            if let offset {
                settings.offsetX = Double(offset.width)
                settings.offsetY = Double(offset.height)
            }
            guard let extent = WatermarkRenderer.placedMark(settings, canvasSize: render)?.extent,
                  !extent.isInfinite, !extent.isEmpty else { return nil }
            return extent
        }
    }

    /// プレビューの中での枠(左上が原点の pt)
    private func previewRect(_ target: PreviewTelopTarget, canvas: CGRect) -> CGRect? {
        let render = player.renderSize
        guard render.width > 0, render.height > 0, canvas.width > 0,
              let pixel = pixelRect(target, offset: nil) else { return nil }
        let scale = canvas.width / render.width
        return CGRect(x: canvas.minX + pixel.minX * scale,
                      y: canvas.minY + (render.height - pixel.maxY) * scale,
                      width: pixel.width * scale,
                      height: pixel.height * scale)
    }

    /// いま映っている場所の、基本の場所からのずれ(割合。右・下が正)。
    /// 保存してあるずれは、映像の端で止められた分だけ実際より大きいことがあるので、映っている場所から数え直す
    /// (そのまま使うと、端まで寄せたあと、戻す向きにドラッグしてもしばらく動かない)
    private func shownOffset(_ target: PreviewTelopTarget) -> CGSize {
        let render = player.renderSize
        guard render.width > 0, render.height > 0,
              let base = pixelRect(target, offset: .zero),
              let current = pixelRect(target, offset: nil) else { return .zero }
        return CGSize(width: (current.midX - base.midX) / render.width,
                      height: -(current.midY - base.midY) / render.height)
    }

    // MARK: - ドラッグ

    private func dragGesture(canvas: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { value in
                guard let target, canvas.width > 0, canvas.height > 0 else { return }
                if startOffset == nil {
                    guard pixelRect(target, offset: nil) != nil else { return }
                    player.pause()
                    player.beginInteraction()
                    startOffset = shownOffset(target)
                }
                guard let start = startOffset else { return }
                write(CGSize(width: start.width + value.translation.width / canvas.width,
                             height: start.height + value.translation.height / canvas.height),
                      to: target)
            }
            .onEnded { _ in finish() }
    }

    private func write(_ offset: CGSize, to target: PreviewTelopTarget) {
        guard offset.width.isFinite, offset.height.isFinite else { return }
        let x = Double(min(max(offset.width, -1), 1))
        let y = Double(min(max(offset.height, -1), 1))
        switch target {
        case .lowerThird(let id):
            guard let index = project.lowerThirds.firstIndex(where: { $0.id == id }) else { return }
            project.lowerThirds[index].offsetX = x
            project.lowerThirds[index].offsetY = y
        case .watermark:
            project.watermark.offsetX = x
            project.watermark.offsetY = y
        }
    }

    /// ドラッグの終わり(キャンセルを含む)。ずれを映っている場所の分に直してから、合成を作り直させる
    private func finish() {
        guard startOffset != nil else { return }
        startOffset = nil
        if let target {
            write(shownOffset(target), to: target)
        }
        player.endInteraction()
    }
}
