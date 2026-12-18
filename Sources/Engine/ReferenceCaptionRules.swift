import Foundation
import CoreGraphics

// MARK: - 参考動画から読み取った文字の特徴
//
// x / y は左上を原点とする 0...1 の座標。
// textKey は分析中だけ使用し、保存・送信しない。

struct ReferenceCaptionHit: Equatable {
    let frame: Int
    let textKey: Int

    let x: Double
    let y: Double
    let width: Double
    let height: Double

    let confidence: Double
    let color: SubtitleColor?
}

struct ReferenceCaptionResult: Equatable {
    let frame: Int
    let x: Double
    let y: Double
    let height: Double
    let color: SubtitleColor?
    let frameCount: Int
    let differentTexts: Int
    let reliable: Bool
}

enum ReferenceCaptionRules {
    static let maximumSamples = 24
    static let minimumFrames = 3
    static let minimumTexts = 3

    static func sampleTimes(duration: Double) -> [Double] {
        guard duration.isFinite, duration > 0.1 else { return [] }

        let count = min(
            maximumSamples,
            max(3, Int(min(duration * 2, Double(maximumSamples))))
        )

        return (0..<count).map { index in
            duration * (Double(index) + 0.5) / Double(count)
        }
    }

    static func usable(_ item: ReferenceCaptionHit) -> Bool {
        guard item.x.isFinite,
        item.y.isFinite,
        item.width.isFinite,
        item.height.isFinite,
        item.confidence.isFinite else {
            return false
        }

        guard item.frame >= 0,
        item.confidence >= 0.45,
        (0...1).contains(item.x),
        (0...1).contains(item.y),
        item.width >= 0.075,
        item.width <= 1,
        item.height >= 0.012,
        item.height <= 0.19 else {
            return false
        }

        return true
    }

    static func similar(
        _ a: ReferenceCaptionHit,
        _ b: ReferenceCaptionHit
    ) -> Bool {
        let small = min(a.height, b.height)
        let large = max(a.height, b.height)

        guard small > 0 else { return false }

        // 位置を整数の箱に丸めない。
        // 箱の境界にある字幕が別々の候補になるのを避ける。
        return abs(a.y - b.y) <= 0.036 &&
        abs(a.x - b.x) <= 0.22 &&
        large / small <= 1.8
    }

    static func median(_ values: [Double]) -> Double {
        let ordered = values.filter(\.isFinite).sorted()
        guard !ordered.isEmpty else { return 0 }

        let middle = ordered.count / 2

        if ordered.count.isMultiple(of: 2) {
            return (ordered[middle - 1] + ordered[middle]) / 2
        }

        return ordered[middle]
    }

    static func commonColor(
        _ values: [SubtitleColor]
    ) -> SubtitleColor? {
        guard values.count >= 2 else { return nil }

        var best: SubtitleColor?
        var bestCount = 0

        for item in SubtitleColor.allCases {
            let count = values.filter { $0 == item }.count

            if count > bestCount {
                bestCount = count
                best = item
            }
        }

        guard bestCount * 2 > values.count else {
            return nil
        }

        return best
    }

    private static func onePerFrame(
        _ hits: [ReferenceCaptionHit],
        near anchor: ReferenceCaptionHit
    ) -> [ReferenceCaptionHit] {
        var result: [Int: ReferenceCaptionHit] = [:]

        for hit in hits where similar(hit, anchor) {
            let old = result[hit.frame]

            let score = hit.confidence
            - abs(hit.y - anchor.y) * 5
            - abs(hit.x - anchor.x)

            if let old {
                let oldScore = old.confidence
                - abs(old.y - anchor.y) * 5
                - abs(old.x - anchor.x)

                if score <= oldScore { continue }
            }

            result[hit.frame] = hit
        }

        return result.values.sorted { $0.frame < $1.frame }
    }

    static func best(
        _ input: [ReferenceCaptionHit]
    ) -> ReferenceCaptionResult? {
        let hits = input.filter(usable)

        var winner: ReferenceCaptionResult?
        var bestScore = -Double.infinity

        for anchor in hits {
            let group = onePerFrame(hits, near: anchor)

            guard group.count >= minimumFrames else { continue }

            var frequencies: [Int: Int] = [:]

            for hit in group {
                frequencies[hit.textKey, default: 0] += 1
            }

            // ほぼずっと同じ文字のものはロゴや透かしの可能性が高い。
            let maximumCount = frequencies.values.max() ?? 0

            guard frequencies.count >= minimumTexts,
            Double(maximumCount) / Double(group.count) < 0.75
            else {
                continue
            }

            let x = median(group.map(\.x))
            let y = median(group.map(\.y))
            let height = median(group.map(\.height))

            let confidence = group.map(\.confidence)
                .reduce(0, +) / Double(group.count)

            let score =
            Double(group.count) * 2 +
            Double(frequencies.count) +
            confidence * 3 +
            (1 - abs(x - 0.5) * 2) * 3 +
            (y >= 0.5 ? 1.5 : 0)

            guard score > bestScore else { continue }

            let representative = group.min {
                abs($0.y - y) + abs($0.x - x) * 0.2
                < abs($1.y - y) + abs($1.x - x) * 0.2
            }

            guard let representative else { continue }

            bestScore = score

            winner = ReferenceCaptionResult(
                frame: representative.frame,
                x: x,
                y: y,
                height: height,
                color: commonColor(group.compactMap(\.color)),
                frameCount: group.count,
                differentTexts: frequencies.count,
                reliable: group.count >= 5 &&
                frequencies.count >= 4 &&
                confidence >= 0.7
            )
        }

        return winner
    }

    // MARK: - 映像の縦横比

    static func aspect(
        width: Double,
        height: Double
    ) -> CanvasAspect {
        guard width.isFinite, height.isFinite,
        width > 0, height > 0 else {
            return .original
        }

        let actual = width / height

        let choices: [(CanvasAspect, Double)] = [
            (.portrait9x16, 9.0 / 16.0),
            (.landscape16x9, 16.0 / 9.0),
            (.square, 1),
            (.portrait4x5, 4.0 / 5.0),
            (.landscape4x3, 4.0 / 3.0),
            (.portrait3x4, 3.0 / 4.0)
        ]

        guard let nearest = choices.min(by: {
                abs(log(actual / $0.1)) < abs(log(actual / $1.1))
            }) else {
            return .original
        }

        guard abs(log(actual / nearest.1)) <= 0.09 else {
            return .original
        }

        return nearest.0
    }

    // MARK: - 字幕サイズ

    static func sizeRatio(
        height: Double,
        widthPixels: Double,
        heightPixels: Double
    ) -> CGFloat {
        guard height.isFinite,
        widthPixels.isFinite,
        heightPixels.isFinite,
        widthPixels > 0,
        heightPixels > 0 else {
            return SubtitleStyle.starter.sizeRatio
        }

        // Video Mania では短辺に対する文字の大きさ。
        let shortSide = min(widthPixels, heightPixels)

        let ratio = height * heightPixels / shortSide

        return min(
            max(CGFloat(ratio), SubtitleStyle.sizeRange.lowerBound),
            SubtitleStyle.sizeRange.upperBound
        )
    }

    static func style(
        result: ReferenceCaptionResult,
        width: Double,
        height: Double
    ) -> SubtitleStyle {
        var value = SubtitleStyle()

        // 中央からの移動量として保持する。
        // 縦と横で異なる既定の下余白に依存しない。
        value.position = .center
        value.offsetX = min(max(result.x - 0.5, -0.4), 0.4)
        value.offsetY = min(max(result.y - 0.5, -0.45), 0.45)

        value.sizeRatio = sizeRatio(
            height: result.height,
            widthPixels: width,
            heightPixels: height
        )

        value.template = .plain
        value.color = result.color ?? .white
        value.hasBackground = false
        value.displayMode = .original

        return value
    }

    static func makePattern(
        name: String,
        style: SubtitleStyle,
        aspect: CanvasAspect
    ) -> VideoPattern {
        var canvas = CanvasSettings()
        canvas.aspect = aspect

        let source = ProjectSnapshot(
            clips: [],
            subtitles: [],
            subtitleStyle: style,
            audio: AudioSettings(),
            canvas: canvas
        )

        var item = VideoPattern(source: source, name: name)
        item.captionOnly = true

        return item
    }

    // MARK: - 色の候補
    //
    // 読み取れない色を無理に 4 色のどれかへ変えない。

    static func pixelColor(
        red: Int,
        green: Int,
        blue: Int
    ) -> SubtitleColor? {
        if red >= 205 && green >= 205 && blue >= 205 &&
        max(red, max(green, blue)) -
        min(red, min(green, blue)) <= 42 {
            return .white
        }

        if red <= 46 && green <= 46 && blue <= 46 {
            return .black
        }

        if red >= 180 && green >= 145 && blue <= 130 &&
        red - blue >= 80 && green - blue >= 55 {
            return .yellow
        }

        if blue >= 175 && green >= 160 &&
        blue - red >= 48 && green - red >= 35 {
            return .cyan
        }

        return nil
    }
}
