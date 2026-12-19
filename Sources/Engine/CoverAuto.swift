import UIKit

// =====================================================================
// カバー画像の「おまかせ」: 背景にするコマとタイトルを自動で選ぶ。
//   - コマ: 作品の中から何枚か見て、暗すぎず・白飛びせず・はっきりしているものを選ぶ(端末の中だけで計算)
//   - タイトル: 画面に大きく出している文字 → 章タイトル → 最初の字幕 の順で短い言葉を借りる。
//     すでにタイトルを書いてあるときは変えない
//   - 顔や内容の良し悪しは見ていない(選び直せるように、選んだ後も手で変えられる)
// =====================================================================

enum CoverAuto {
    static let candidates = 12
    static let titleLimit = 16

    /// 見るコマの時刻(最初と最後の 4% は、暗転やロゴが多いので外す)
    static func times(duration: Double, count: Int = candidates) -> [Double] {
        guard duration.isFinite, duration > 0, count > 0 else { return [] }
        let from = duration * 0.04
        let span = duration * 0.92
        return (0..<count).map { from + span * (Double($0) + 0.5) / Double(count) }
    }

    /// 明るさ(0...255)の格子から点数を付ける。高いほどカバー向き
    static func score(luma: [UInt8], width: Int, height: Int) -> Double {
        guard width >= 3, height >= 3, luma.count == width * height else { return 0 }
        var sum = 0.0
        for v in luma { sum += Double(v) }
        let mean = sum / Double(luma.count) / 255
        var variance = 0.0
        for v in luma {
            let d = Double(v) / 255 - mean
            variance += d * d
        }
        let contrast = (variance / Double(luma.count)).squareRoot()
        // となりとの差(はっきりしているほど大きい)
        var edges = 0.0
        for y in 0..<(height - 1) {
            for x in 0..<(width - 1) {
                let i = y * width + x
                edges += abs(Double(luma[i]) - Double(luma[i + 1])) + abs(Double(luma[i]) - Double(luma[i + width]))
            }
        }
        let sharp = edges / Double((width - 1) * (height - 1)) / 255
        // 暗すぎ・白飛びは大きく下げる。ほどよい明るさ(0.5 前後)をいちばん高く
        let exposure: Double
        if mean < 0.12 || mean > 0.92 {
            exposure = 0.05
        } else {
            exposure = 1 - min(1, abs(mean - 0.5) / 0.5) * 0.6
        }
        return exposure * (min(contrast, 0.35) / 0.35 * 0.5 + min(sharp, 0.2) / 0.2 * 0.5)
    }

    /// いちばん点数の高い時刻。同じ点なら前のほう。どれも使えない(真っ暗など)ときは nil
    static func best(_ scored: [(time: Double, score: Double)]) -> Double? {
        var winner: (time: Double, score: Double)?
        for item in scored where item.score.isFinite && item.score > 0.02 {
            if winner == nil || item.score > winner!.score + 1e-9 { winner = item }
        }
        return winner?.time
    }

    static func luma(_ image: UIImage, side: Int = 32) -> [UInt8]? {
        guard let cg = image.cgImage, side >= 3 else { return nil }
        var pixels = [UInt8](repeating: 0, count: side * side)
        let ok = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .low
            context.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        return ok ? pixels : nil
    }

    static func score(_ image: UIImage) -> Double {
        guard let pixels = luma(image) else { return 0 }
        return score(luma: pixels, width: 32, height: 32)
    }

    /// タイトルに借りる言葉。無ければ空
    static func title(_ snapshot: ProjectSnapshot) -> String {
        let texts = snapshot.textClips
            .filter { !$0.isSticker && !$0.isMosaic && $0.start < 8 }
            .sorted { $0.style.sizeRatio * $0.scale > $1.style.sizeRatio * $1.scale }
            .map { TextRenderer.visibleText(of: $0) }
        let captions = snapshot.subtitles.sorted { $0.start < $1.start }.prefix(1).map(\.text)
        for raw in texts + captions {
            let short = shortened(raw)
            if !short.isEmpty { return short }
        }
        return ""
    }

    /// 1 行目を、句読点か上限で切る
    static func shortened(_ raw: String, limit: Int = titleLimit) -> String {
        let line = raw.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        var result = ""
        for ch in line {
            if "。!?！？".contains(ch) { break }
            if result.count >= limit { break }
            if "、,，".contains(ch), result.count >= 6 { break }
            result.append(ch)
        }
        return result.trimmingCharacters(in: CharacterSet(charactersIn: " 、,"))
    }
}
