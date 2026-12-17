import Foundation
import AVFoundation
import UIKit
import ImageIO
import UniformTypeIdentifiers

// =====================================================================
// GIF 書き出し。合成(CompositionBuilder.build)した映像から
// AVAssetImageGenerator でコマを取り出し、ImageIO でアニメーション GIF にする。
// =====================================================================

enum GIFExporterError: LocalizedError {
    case invalidRange
    case cannotCreateDestination
    case noFrames
    case finalizeFailed
    /// 読めない素材がある(文は動画の書き出しと同じ。素材の名前と直し方が入っている)
    case unreadableMedia(String)

    var errorDescription: String? {
        switch self {
        case .unreadableMedia(let message): return message
        case .invalidRange: return String(localized: "GIF の範囲が正しくありません")
        case .cannotCreateDestination: return String(localized: "GIF ファイルを作成できませんでした")
        case .noFrames: return String(localized: "GIF にするコマを取り出せませんでした")
        case .finalizeFailed: return String(localized: "GIF の書き込みに失敗しました")
        }
    }
}

enum GIFExporter {
    /// 1 本あたりの最大コマ数(容量と時間の上限)
    static let maximumFrames = 900
    /// 作り終えるまで溜めておくコマの大きさの目安(バイト)。縦長・大きい横幅ではコマ数の上限を下げる(メモリ不足で落ちないように)
    private static let frameMemoryBudget: Double = 500_000_000

    /// この大きさ(ピクセル)のコマで作れる最大のコマ数(maximumFrames とメモリの目安の小さいほう。少なくとも 30)。
    /// 範囲がこれを超えるときは、コマの間隔を広げて範囲の最後まで入れる(書き出し画面でも同じ値で「間引きます」と出す)
    static func frameLimit(for size: CGSize) -> Int {
        let bytesPerFrame = max(1, Double(size.width) * Double(size.height) * 4)
        let byMemory = Int(frameMemoryBudget / bytesPerFrame)
        return max(30, min(maximumFrames, byMemory))
    }

    /// tmp/VideoManiaGIF(必要に応じて作成)
    static var outputDirectory: URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("VideoManiaGIF", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    /// [start, end](出力タイムライン上の秒)を GIF にして URL を返す。progress は 0...1
    static func export(snapshot: ProjectSnapshot,
                       start: Double,
                       end: Double,
                       fps: Int = 12,
                       maxWidth: CGFloat = 480,
                       progress: ((Double) -> Void)?) async throws -> URL {
        let built: BuiltComposition
        do {
            built = try await CompositionBuilder.build(snapshot, purpose: .preview, requireLUT: true)
        } catch let builderError as CompositionBuilderError {
            // どのクリップも読めなかった: 読めない素材として名前を伝える(動画の書き出しと同じ)
            if case .unreadableMedia(let items) = builderError,
               let message = ExportManager.unreadableMediaMessage(items) {
                throw GIFExporterError.unreadableMedia(message)
            }
            throw builderError
        }
        try Task.checkCancellation()
        // 読めない素材があるときは、黒いコマや抜けた素材の入った GIF を作らない(動画の書き出しと同じく、作る前に止める)
        if let message = ExportManager.unreadableMediaMessage(built.unreadableMedia) {
            throw GIFExporterError.unreadableMedia(message)
        }

        let total = built.duration.seconds
        let rangeStart = max(0, min(start, end))
        var rangeEnd = max(start, end)
        if total.isFinite && total > 0 { rangeEnd = min(rangeEnd, total) }
        guard rangeEnd - rangeStart >= 0.1 else { throw GIFExporterError.invalidRange }

        let rate = max(1, min(30, fps))

        let renderSize = built.renderSize
        let scale = min(1, max(16, maxWidth) / max(1, renderSize.width))
        let targetSize = CGSize(width: max(16, (renderSize.width * scale).rounded()),
                                height: max(16, (renderSize.height * scale).rounded()))

        // コマ数が上限を超えるときは、先頭だけで切らずに、コマの間隔を広げて範囲の最後まで入れる
        // (以前は上限で打ち切っていたので、長い範囲は最初の 60〜112 秒しか入らなかった)
        let rangeLength = rangeEnd - rangeStart
        let limit = frameLimit(for: targetSize)
        var frameInterval = 1.0 / Double(rate)
        var frameCount = Int((rangeLength * Double(rate)).rounded(.down))
        if frameCount > limit {
            frameCount = limit
            frameInterval = rangeLength / Double(limit)
        }
        frameCount = max(1, frameCount)

        let generator = AVAssetImageGenerator(asset: built.composition)
        generator.videoComposition = built.videoComposition
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = targetSize
        let tolerance = CMTime(seconds: frameInterval / 2, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        // 前に作った GIF は消す(tmp に溜まらないように)。GIF を送るのは書き出し画面からだけで、
        // 新しい GIF を作るときには共有シートは閉じているので、使い中のものは無い
        let directory = outputDirectory
        if let oldFiles = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            for file in oldFiles {
                try? FileManager.default.removeItem(at: file)
            }
        }
        let url = directory.appendingPathComponent("VideoMania_\(formatter.string(from: Date())).gif")
        if FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        }
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, frameCount, nil) else {
            throw GIFExporterError.cannotCreateDestination
        }
        let fileProperties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]
        ]
        CGImageDestinationSetProperties(destination, fileProperties as CFDictionary)
        let frameProperties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFDelayTime: frameInterval,
                kCGImagePropertyGIFUnclampedDelayTime: frameInterval
            ]
        ]

        // コマ数は作成時に宣言した数と合わせる必要があるため、取れなかったコマは直前のコマ(または黒)で埋める
        var lastImage: CGImage?
        var added = 0
        var succeeded = 0
        for i in 0..<frameCount {
            try Task.checkCancellation()
            let seconds = rangeStart + Double(i) * frameInterval
            let time = CMTime(seconds: seconds, preferredTimescale: 600)
            var image: CGImage?
            if let result = try? await generator.image(at: time) {
                image = result.image
                succeeded += 1
            } else {
                image = lastImage ?? blackImage(size: targetSize)
            }
            guard let image else { continue }
            lastImage = image
            CGImageDestinationAddImage(destination, image, frameProperties as CFDictionary)
            added += 1
            progress?(Double(i + 1) / Double(frameCount))
        }
        guard added > 0, succeeded > 0 else {
            try? FileManager.default.removeItem(at: url)
            throw GIFExporterError.noFrames
        }
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: url)
            throw GIFExporterError.finalizeFailed
        }
        return url
    }

    private static func blackImage(size: CGSize) -> CGImage? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let image = renderer.image { context in
            UIColor.black.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        return image.cgImage
    }
}
