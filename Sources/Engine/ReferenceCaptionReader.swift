import Foundation
import AVFoundation
import Vision
import UIKit
import CoreTransferable
import UniformTypeIdentifiers

// MARK: - 一時的な参考動画

final class ReferenceMovieFile: @unchecked Sendable {
    let url: URL

    init(copying source: URL) throws {
        let ext = source.pathExtension.isEmpty
            ? "mov"
            : source.pathExtension

        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent(
            "vm-reference-" + UUID().uuidString
        )
            .appendingPathExtension(ext)

        do {
            try FileManager.default.copyItem(
                at: source,
                to: destination
            )
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }

        url = destination
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }
}

struct ReferenceMovieTransfer: Transferable {
    let file: ReferenceMovieFile

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            ReferenceMovieTransfer(
                file: try ReferenceMovieFile(copying: received.file)
            )
        }
    }
}

// MARK: - 読み取り結果

struct ReferenceCaptionAnalysis {
    let image: UIImage
    let width: Double
    let height: Double
    let duration: Double
    let candidate: ReferenceCaptionResult?
    let analyzedFrames: Int
    var rhythm: ReferenceRhythm? = nil

    var aspect: CanvasAspect {
        ReferenceCaptionRules.aspect(
            width: width,
            height: height
        )
    }

    var suggestedStyle: SubtitleStyle {
        guard let candidate else {
            return SubtitleStyle.starter
        }

        return ReferenceCaptionRules.style(
            result: candidate,
            width: width,
            height: height
        )
    }
}

enum ReferenceCaptionError: LocalizedError {
    case invalidVideo
    case noFrames
    case recognitionFailed

    var errorDescription: String? {
        switch self {
            case .invalidVideo:
            return String(localized: "動画の長さを読み取れませんでした。別の動画を選んでください。")
            case .noFrames:
            return String(localized: "動画の映像を読み取れませんでした。写真アプリで再生できるか確認してください。")
            case .recognitionFailed:
            return String(localized: "文字の読み取りに失敗しました。別の動画をお試しください。")
        }
    }
}

// MARK: - 色の読み取り

enum ReferenceCaptionPixels {
    static func color(
        image: CGImage,
        box: CGRect
    ) -> SubtitleColor? {
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)

        // Vision は左下基準、CGImage の切り出しは左上基準。
        let rect = CGRect(
            x: box.minX * width,
            y: (1 - box.maxY) * height,
            width: box.width * width,
            height: box.height * height
        )
            .integral
            .intersection(
            CGRect(x: 0, y: 0, width: width, height: height)
        )

        guard !rect.isNull, rect.width >= 4, rect.height >= 4,
        let crop = image.cropping(to: rect) else {
            return nil
        }

        let w = min(crop.width, 240)
        let h = min(crop.height, 64)
        let bytesPerRow = w * 4

        var bytes = [UInt8](
            repeating: 0,
            count: bytesPerRow * h
        )

        return bytes.withUnsafeMutableBytes { raw -> SubtitleColor? in
            guard let base = raw.baseAddress,
            let context = CGContext(
                data: base,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo:
                CGBitmapInfo.byteOrder32Big.rawValue |
                CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                return nil
            }

            context.interpolationQuality = .medium

            context.draw(
                crop,
                in: CGRect(x: 0, y: 0, width: w, height: h)
            )

            let p = raw.bindMemory(to: UInt8.self)

            var counts = [Int](repeating: 0, count: 4)
            var edges = 0

            for y in 1..<(h - 1) {
                for x in 1..<(w - 1) {
                    let i = (y * w + x) * 4

                    let r = Int(p[i])
                    let g = Int(p[i + 1])
                    let b = Int(p[i + 2])

                    let left = i - 4
                    let right = i + 4
                    let up = i - bytesPerRow
                    let down = i + bytesPerRow

                    let value = (r + g * 2 + b) / 4

                    var contrast = 0

                    for other in [left, right, up, down] {
                        let otherValue = (
                            Int(p[other]) +
                            Int(p[other + 1]) * 2 +
                            Int(p[other + 2])
                        ) / 4

                        contrast = max(
                            contrast,
                            abs(value - otherValue)
                        )
                    }

                    // ベタ塗りの背景をなるべく除く。
                    guard contrast >= 32 else { continue }

                    edges += 1

                    guard let color = ReferenceCaptionRules.pixelColor(
                        red: r,
                        green: g,
                        blue: b
                    ) else {
                        continue
                    }

                    switch color {
                        case .white:
                        counts[0] += 1
                        case .yellow:
                        counts[1] += 1
                        case .cyan:
                        counts[2] += 1
                        case .black:
                        counts[3] += 1
                    }
                }
            }

            guard edges >= 12 else { return nil }

            // 黄色や水色の文字には黒い縁が付いていることが多い。
            if counts[1] >= 8,
            counts[1] > counts[2],
            counts[1] * 10 >= edges {
                return .yellow
            }

            if counts[2] >= 8,
            counts[2] > counts[1],
            counts[2] * 10 >= edges {
                return .cyan
            }

            let white = counts[0]
            let black = counts[3]

            if white >= 10,
            white * 5 >= edges,
            white >= black {
                return .white
            }

            if black >= 10,
            black * 5 >= edges,
            black > white * 2 {
                return .black
            }

            return nil
        }
    }
}

// MARK: - 完成動画の分析
//
// 画像をすべてメモリに残さない。
// 各コマから必要な特徴だけ取り出し、代表の 1 枚を最後に読む。

actor ReferenceCaptionReader {
    func read(
        file: ReferenceMovieFile,
        progress: @escaping @MainActor (Double) -> Void
    ) async throws -> ReferenceCaptionAnalysis {
        let asset = AVURLAsset(url: file.url)
        let duration = try await asset.load(.duration).seconds

        guard duration.isFinite, duration > 0.1 else {
            throw ReferenceCaptionError.invalidVideo
        }

        let times = ReferenceCaptionRules.sampleTimes(
            duration: duration
        )

        guard !times.isEmpty else {
            throw ReferenceCaptionError.invalidVideo
        }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 960, height: 960)

        let tolerance = CMTime(seconds: 0.08, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance

        var hits: [ReferenceCaptionHit] = []
        var readable: [Int] = []
        var recognized = 0

        for (index, seconds) in times.enumerated() {
            try Task.checkCancellation()

            let time = CMTime(
                seconds: seconds,
                preferredTimescale: 600
            )

            do {
                let frame = try await generator.image(at: time)

                try Task.checkCancellation()

                readable.append(index)

                let values = try autoreleasepool {
                    try Self.detect(
                        in: frame.image,
                        frame: index
                    )
                }

                recognized += 1
                hits.append(contentsOf: values)
            } catch is CancellationError {
                generator.cancelAllCGImageGeneration()
                throw CancellationError()
            } catch {
                // 一部のコマだけ読み取れない場合は続ける。
            }

            await progress(
                Double(index + 1) / Double(times.count) * 0.50
            )
        }

        try Task.checkCancellation()

        guard !readable.isEmpty else {
            throw ReferenceCaptionError.noFrames
        }

        guard recognized > 0 else {
            throw ReferenceCaptionError.recognitionFailed
        }

        let candidate = ReferenceCaptionRules.best(hits)

        let index = candidate?.frame
            ?? readable[readable.count / 2]

        guard times.indices.contains(index) else {
            throw ReferenceCaptionError.noFrames
        }

        let imageTime = CMTime(
            seconds: times[index],
            preferredTimescale: 600
        )

        let picture = try await generator.image(at: imageTime)

        try Task.checkCancellation()

        let rhythm = try await ReferenceRhythmReader().analyze(file,duration:duration) { fraction in
            progress(0.50 + fraction * 0.50)
        }
        try Task.checkCancellation()
        await progress(1)

        return ReferenceCaptionAnalysis(
            image: UIImage(cgImage: picture.image),
            width: Double(picture.image.width),
            height: Double(picture.image.height),
            duration: duration,
            candidate: candidate,
            analyzedFrames: recognized,
            rhythm: rhythm
        )
    }

    private static func detect(
        in image: CGImage,
        frame: Int
    ) throws -> [ReferenceCaptionHit] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.minimumTextHeight = 0.012

        let supported = try request.supportedRecognitionLanguages()

        let preferred = [
            "ja-JP",
            "en-US",
            "ko-KR",
            "zh-Hans"
        ].filter {
            supported.contains($0)
        }

        if !preferred.isEmpty {
            request.recognitionLanguages = preferred
        }

        let handler = VNImageRequestHandler(
            cgImage: image,
            orientation: .up,
            options: [:]
        )

        try handler.perform([request])

        var values: [ReferenceCaptionHit] = []

        let observations = (request.results ?? [])
            .sorted {
            $0.boundingBox.width > $1.boundingBox.width
        }
            .prefix(24)

        for observation in observations {
            guard let text = observation.topCandidates(1).first,
            text.confidence >= 0.45 else {
                continue
            }

            let normalized = text.string
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()

            guard normalized.count >= 2 else { continue }

            let box = observation.boundingBox

            guard box.width >= 0.075,
            box.height >= 0.012,
            box.height <= 0.19 else {
                continue
            }

            let color = ReferenceCaptionPixels.color(
                image: image,
                box: box
            )

            values.append(
                ReferenceCaptionHit(
                    frame: frame,
                    textKey: normalized.hashValue,
                    x: Double(box.midX),
                    y: 1 - Double(box.midY),
                    width: Double(box.width),
                    height: Double(box.height),
                    confidence: Double(text.confidence),
                    color: color
                )
            )
        }

        return values
    }
}
