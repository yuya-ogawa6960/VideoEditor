import SwiftUI
import UIKit

// MARK: - 素材なしで試せるサンプル作品
//
// 初めての人が、自分の動画を選ぶ前に編集画面を触れるようにする。
// 写真へのアクセスを求めない。ポイントも AI も通信も使わない。
// 映像はアプリの中で描いた 4 枚の絵(色の背景と記号)で、字幕と見出しを付けておく。
// 絵は Media フォルダに同じ名前で置き、サンプルを何度作っても増やさない。

enum SampleProject {
    struct Scene: Equatable {
        var symbol: String
        /// 背景の色(上・下)
        var top: UInt32
        var bottom: UInt32
        var caption: String
    }

    static let sceneSeconds = 3.0
    static let imageSize = CGSize(width: 1080, height: 1920)

    static var title: String { String(localized: "サンプル作品") }
    static var heading: String { String(localized: "私の朝のルーティン") }

    static var scenes: [Scene] {
        [
            Scene(symbol: "sun.max.fill", top: 0xFFB347, bottom: 0xFF6F61,
                  caption: String(localized: "これはサンプルです。再生して確かめてみましょう")),
            Scene(symbol: "cup.and.saucer.fill", top: 0x6A82FB, bottom: 0x3A3F8F,
                  caption: String(localized: "字幕をタップすると、文字や見た目を変えられます")),
            Scene(symbol: "figure.walk", top: 0x43C6AC, bottom: 0x1E6F73,
                  caption: String(localized: "下の並びをドラッグすると、順番や長さを変えられます")),
            Scene(symbol: "sparkles", top: 0xC471ED, bottom: 0x5B2A86,
                  caption: String(localized: "右上から書き出せます。次は自分の動画で作りましょう"))
        ]
    }

    static func fileName(_ index: Int) -> String {
        "sample_scene_\(index + 1).jpg"
    }

    /// 字幕の時間(場面の頭と終わりを少し空ける。重ならない)
    static func captionRange(_ index: Int) -> ClosedRange<Double> {
        let start = Double(index) * sceneSeconds
        return (start + 0.2)...(start + sceneSeconds - 0.2)
    }

    // MARK: 絵を用意する

    /// 4 枚の絵を用意して URL を返す。すでにあれば描き直さない。1 枚でも用意できなければ nil
    static func prepareImages(in directory: URL) -> [URL]? {
        let fm = FileManager.default
        var urls: [URL] = []

        for (index, scene) in scenes.enumerated() {
            let url = directory.appendingPathComponent(fileName(index))

            if !fm.fileExists(atPath: url.path) {
                guard let data = render(scene).jpegData(compressionQuality: 0.9) else {
                    return nil
                }

                do {
                    try fm.createDirectory(at: directory, withIntermediateDirectories: true)
                    try data.write(to: url, options: .atomic)
                } catch {
                    return nil
                }
            }

            urls.append(url)
        }

        return urls
    }

    static func render(_ scene: Scene) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true

        return UIGraphicsImageRenderer(size: imageSize, format: format).image { context in
            let cg = context.cgContext
            let colors = [color(scene.top).cgColor, color(scene.bottom).cgColor] as CFArray

            if let gradient = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: colors,
                locations: [0, 1]
            ) {
                cg.drawLinearGradient(
                    gradient,
                    start: .zero,
                    end: CGPoint(x: 0, y: imageSize.height),
                    options: []
                )
            } else {
                color(scene.top).setFill()
                cg.fill(CGRect(origin: .zero, size: imageSize))
            }

            // 記号は字幕(下)と見出し(上)に重ならないよう、真ん中より少し上に描く
            let config = UIImage.SymbolConfiguration(pointSize: 360, weight: .semibold)
            if let symbol = UIImage(systemName: scene.symbol, withConfiguration: config)?
                .withTintColor(UIColor.white.withAlphaComponent(0.92), renderingMode: .alwaysOriginal) {
                let size = symbol.size
                symbol.draw(at: CGPoint(
                    x: (imageSize.width - size.width) / 2,
                    y: imageSize.height * 0.44 - size.height / 2
                ))
            }
        }
    }

    private static func color(_ hex: UInt32) -> UIColor {
        UIColor(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }

    // MARK: 作品を組み立てる

    /// 絵から作品を組み立てる(縦 9:16、場面ごとに字幕、最初に見出し)。絵の数が合わなければ nil
    static func snapshot(images: [URL], thumbnails: Bool = true) -> ProjectSnapshot? {
        let list = scenes
        guard images.count == list.count, !list.isEmpty else { return nil }

        var result = EditorProject().snapshot()
        result.canvas.aspect = .portrait9x16
        result.canvas.scaling = .fitBlur
        result.canvas.burnInSubtitles = true

        result.clips = images.enumerated().map { index, url in
            var clip = Clip(
                url: url,
                duration: MediaStore.imageSourceDuration,
                naturalSize: imageSize,
                preferredTransform: .identity,
                hasAudio: false,
                thumbnail: thumbnails
                    ? MediaStore.makeImageClipThumbnail(url: url, maxPixel: 320)
                    : nil,
                name: String(localized: "サンプル \(index + 1)")
            )
            clip.stillImageURL = url
            clip.startTime = 0
            clip.endTime = sceneSeconds
            clip.isMuted = true
            return clip
        }

        result.subtitles = list.enumerated().map { index, scene in
            let range = captionRange(index)
            return SubtitleCue(start: range.lowerBound, end: range.upperBound, text: scene.caption)
        }

        var headline = TextClip(text: heading, start: 0.2)
        headline.duration = sceneSeconds - 0.4
        headline.center = NormalizedPoint(x: 0.5, y: 0.16)
        result.textClips = [headline]

        return result
    }

    // MARK: 一覧に足す

    /// サンプル作品を作って一覧に足す。作れなければ何も残さず nil
    @MainActor
    static func create(library: ProjectLibrary = .shared) -> ProjectMeta? {
        guard let images = prepareImages(in: MediaStore.mediaDirectory),
              let snapshot = snapshot(images: images) else {
            return nil
        }

        let meta = library.create(name: title, mediaMode: .appCopy)

        guard ProjectStore.saveNow(snapshot, projectID: meta.id) else {
            library.delete(id: meta.id)
            return nil
        }

        return meta
    }
}

// MARK: - 一覧(作品が 1 つも無いとき)に出すボタン

struct SampleProjectButton: View {
    let open: (ProjectMeta) -> Void

    @State private var failed = false

    var body: some View {
        Button {
            if let meta = SampleProject.create() {
                // 何を作ったか・誰かは送らない。試した回数だけ数える。
                Analytics.shared.track("sample_open")
                open(meta)
            } else {
                failed = true
            }
        } label: {
            VStack(spacing: 2) {
                Label("素材なしで試す(サンプル)", systemImage: "play.rectangle")
                    .font(VM.Font.label(.subheadline))
                Text("写真へのアクセスもポイントも使いません")
                    .font(.caption)
                    .foregroundStyle(VM.skin == .standard ? AnyShapeStyle(.secondary) : AnyShapeStyle(VM.Palette.textSecondary))
            }
                .frame(maxWidth: .infinity, minHeight: 48)
        }
            .buttonStyle(.bordered)
            .alert("サンプルを作れませんでした。端末の空き容量を確認してください。", isPresented: $failed) {
                Button("OK") {}
            }
    }
}
