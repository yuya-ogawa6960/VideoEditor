import Foundation
import CoreVideo

// =====================================================================
// 画の質(おまかせ編集の HighlightAnalyzer が使う)。320 px に縮めた BGRA のコマから:
//   - 明るさ(平均・黒つぶれ・白とびの割合)
//   - ピント(ラプラシアンの分散。小さいほどぼけている)
//   - 4×4 px を平均した輝度の格子(動きの計算用)
//   - 似た画を見分けるための色ヒストグラム(4×4×4)と 8×8 の明暗の配置
// を取り出し、前のコマとの「画面全体のずれ」(手ぶれ・パン)と、ずれを打ち消した後に残る差
// (写っているものの動き)を求める。すべて CPU だけの軽い計算
// =====================================================================

/// 似た画を見分けるための小さな特徴
struct ShotDescriptor {
    /// RGB 各 4 段階の色ヒストグラム(合計 1)
    var histogram: [Float]
    /// 8×8 の明暗の配置(平均 0・分散 1。のっぺりした画は全部 0)
    var layout: [Float]
}

struct ShotFrameMetrics {
    /// 平均輝度 0...255
    var meanLuma: Double
    /// 黒つぶれ(輝度 < 16)の割合
    var darkFraction: Double
    /// 白とび(輝度 > 244)の割合
    var brightFraction: Double
    /// ラプラシアンの分散(ピントの目安)
    var sharpness: Double
    /// 4×4 px 平均の輝度格子
    var grid: [Float]
    var gridWidth: Int
    var gridHeight: Int
    var descriptor: ShotDescriptor
}

/// 前のコマからの画面全体のずれ
struct ShotShift {
    /// 横・縦のずれ(画面の幅・高さに対する割合)
    var dx: Double
    var dy: Double
    /// ずれを打ち消した後に残る差(輝度の平均絶対差。写っているものの動き)
    var residual: Double
    /// 打ち消す前の差
    var raw: Double
    /// 探した範囲の端まで動いた(速いパン・振り回し。ずれは正確ではない)
    var atLimit: Bool
}

enum ShotQuality {
    private static let gridCell = 4
    /// 粗い段(格子をさらに半分にしたもの)で探すずれの範囲(マス)
    private static let coarseRange = 5

    // MARK: - コマの計測

    static func measure(_ buffer: CVPixelBuffer) -> ShotFrameMetrics? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        guard width >= 32, height >= 32 else { return nil }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let source = base.assumingMemoryBound(to: UInt8.self)
        // 大きなコマが来ても 400 px 程度までに間引いて重くしない
        let step = max(1, max(width, height) / 400 + 1)
        let w = width / step
        let h = height / step
        guard w >= 32, h >= 32 else { return nil }

        var luma = [Float](repeating: 0, count: w * h)
        var histogram = [Float](repeating: 0, count: 64)
        var lumaSum = 0.0
        var dark = 0
        var bright = 0
        var histogramCount = 0
        luma.withUnsafeMutableBufferPointer { out in
            histogram.withUnsafeMutableBufferPointer { hist in
                for y in 0..<h {
                    let row = source + (y * step) * bytesPerRow
                    let sampleRow = (y & 1) == 0
                    for x in 0..<w {
                        let p = row + (x * step) * 4
                        let b = Int(p[0])
                        let g = Int(p[1])
                        let r = Int(p[2])
                        let l = (r + 2 * g + b) >> 2
                        out[y * w + x] = Float(l)
                        lumaSum += Double(l)
                        if l < 16 {
                            dark += 1
                        } else if l > 244 {
                            bright += 1
                        }
                        if sampleRow && (x & 1) == 0 {
                            hist[(r >> 6) * 16 + (g >> 6) * 4 + (b >> 6)] += 1
                            histogramCount += 1
                        }
                    }
                }
            }
        }
        let pixelCount = Double(w * h)
        if histogramCount > 0 {
            let scale = 1 / Float(histogramCount)
            for i in 0..<histogram.count { histogram[i] *= scale }
        }

        // ピント: 4 近傍ラプラシアンの分散
        var lapSum = 0.0
        var lapSquares = 0.0
        var lapCount = 0
        luma.withUnsafeBufferPointer { l in
            for y in 1..<(h - 1) {
                let rowIndex = y * w
                for x in 1..<(w - 1) {
                    let i = rowIndex + x
                    let center: Float = 4 * l[i]
                    let around: Float = l[i - 1] + l[i + 1] + l[i - w] + l[i + w]
                    let value = Double(center - around)
                    lapSum += value
                    lapSquares += value * value
                    lapCount += 1
                }
            }
        }
        var sharpness = 0.0
        if lapCount > 0 {
            let mean = lapSum / Double(lapCount)
            sharpness = max(0, lapSquares / Double(lapCount) - mean * mean)
        }

        // 4×4 px 平均の格子
        let gw = w / gridCell
        let gh = h / gridCell
        guard gw >= 8, gh >= 8 else { return nil }
        var grid = [Float](repeating: 0, count: gw * gh)
        let cellArea = Float(gridCell * gridCell)
        luma.withUnsafeBufferPointer { l in
            grid.withUnsafeMutableBufferPointer { g in
                for gy in 0..<gh {
                    for gx in 0..<gw {
                        var sum: Float = 0
                        let y0 = gy * gridCell
                        let x0 = gx * gridCell
                        for yy in 0..<gridCell {
                            let rowIndex = (y0 + yy) * w + x0
                            for xx in 0..<gridCell {
                                sum += l[rowIndex + xx]
                            }
                        }
                        g[gy * gw + gx] = sum / cellArea
                    }
                }
            }
        }

        // 8×8 の明暗の配置(平均 0・分散 1)
        var layout = [Float](repeating: 0, count: 64)
        for cy in 0..<8 {
            let ya = cy * gh / 8
            let yb = max(ya + 1, (cy + 1) * gh / 8)
            for cx in 0..<8 {
                let xa = cx * gw / 8
                let xb = max(xa + 1, (cx + 1) * gw / 8)
                var sum: Float = 0
                var count = 0
                for y in ya..<min(yb, gh) {
                    for x in xa..<min(xb, gw) {
                        sum += grid[y * gw + x]
                        count += 1
                    }
                }
                layout[cy * 8 + cx] = count > 0 ? sum / Float(count) : 0
            }
        }
        var layoutMean: Float = 0
        for v in layout { layoutMean += v }
        layoutMean /= 64
        var layoutVariance: Float = 0
        for v in layout { layoutVariance += (v - layoutMean) * (v - layoutMean) }
        layoutVariance /= 64
        let layoutDeviation = layoutVariance.squareRoot()
        for i in 0..<64 {
            layout[i] = layoutDeviation > 2 ? (layout[i] - layoutMean) / layoutDeviation : 0
        }

        return ShotFrameMetrics(meanLuma: lumaSum / pixelCount,
                                darkFraction: Double(dark) / pixelCount,
                                brightFraction: Double(bright) / pixelCount,
                                sharpness: sharpness,
                                grid: grid, gridWidth: gw, gridHeight: gh,
                                descriptor: ShotDescriptor(histogram: histogram, layout: layout))
    }

    // MARK: - 画面全体のずれ

    /// previous → current の画面全体のずれ。粗い格子(半分)で ±coarseRange マスを総当たりし、
    /// 元の格子で ±1 マスを詰め、放物線で 1 マス未満まで求める。明るさの変化は平均の差で打ち消す
    static func shift(from previous: ShotFrameMetrics, to current: ShotFrameMetrics) -> ShotShift? {
        let w = current.gridWidth
        let h = current.gridHeight
        guard previous.gridWidth == w, previous.gridHeight == h,
              previous.grid.count == w * h, current.grid.count == w * h else { return nil }
        let range = coarseRange
        let hw = w / 2
        let hh = h / 2
        let offset = mean(current.grid) - mean(previous.grid)
        // 粗い段で比べる場所が残らないほど細長い画は、ずれを探さずそのままの差だけ返す
        guard hw - 2 * range >= 4, hh - 2 * range >= 4 else {
            let plain = Double(cost(current.grid, previous.grid, width: w, height: h,
                                    dx: 0, dy: 0, margin: 0, offset: offset))
            return ShotShift(dx: 0, dy: 0, residual: plain, raw: plain, atLimit: false)
        }

        let prevHalf = halve(previous.grid, width: w, height: h)
        let curHalf = halve(current.grid, width: w, height: h)

        var bestCost = Float.greatestFiniteMagnitude
        var bestX = 0
        var bestY = 0
        for dy in -range...range {
            for dx in -range...range {
                let c = cost(curHalf, prevHalf, width: hw, height: hh, dx: dx, dy: dy, margin: range, offset: offset)
                // 同じくらいなら動いていない方を選ぶ(のっぺりした画で勝手にずれを作らない)
                let biased = c + 0.02 * Float(abs(dx) + abs(dy))
                if biased < bestCost {
                    bestCost = biased
                    bestX = dx
                    bestY = dy
                }
            }
        }
        let atLimit = abs(bestX) == range || abs(bestY) == range

        // 元の格子で ±1 マス
        let margin = 2 * range + 1
        let centerX = bestX * 2
        let centerY = bestY * 2
        var costs = [Float](repeating: 0, count: 9)
        var fineBest = Float.greatestFiniteMagnitude
        var fineX = centerX
        var fineY = centerY
        for oy in -1...1 {
            for ox in -1...1 {
                let c = cost(current.grid, previous.grid, width: w, height: h,
                             dx: centerX + ox, dy: centerY + oy, margin: margin, offset: offset)
                costs[(oy + 1) * 3 + (ox + 1)] = c
                if c < fineBest {
                    fineBest = c
                    fineX = centerX + ox
                    fineY = centerY + oy
                }
            }
        }
        let raw = cost(current.grid, previous.grid, width: w, height: h, dx: 0, dy: 0, margin: margin, offset: offset)

        // 1 マス未満(最小が 3×3 の中心のときだけ放物線で詰める)
        var subX = Double(fineX)
        var subY = Double(fineY)
        if fineX == centerX && fineY == centerY {
            let left = Double(costs[3])
            let mid = Double(costs[4])
            let right = Double(costs[5])
            let denomX = left - 2 * mid + right
            if denomX > 1e-6 { subX += max(-0.5, min(0.5, (left - right) / (2 * denomX))) }
            let up = Double(costs[1])
            let down = Double(costs[7])
            let denomY = up - 2 * mid + down
            if denomY > 1e-6 { subY += max(-0.5, min(0.5, (up - down) / (2 * denomY))) }
        }

        return ShotShift(dx: subX / Double(w), dy: subY / Double(h),
                         residual: Double(min(fineBest, raw)), raw: Double(raw), atLimit: atLimit)
    }

    /// cur(x, y) と prev(x - dx, y - dy) の平均絶対差(明るさの差 offset を引く)。margin の内側だけ比べる
    private static func cost(_ cur: [Float], _ prev: [Float], width: Int, height: Int,
                             dx: Int, dy: Int, margin: Int, offset: Float) -> Float {
        let x0 = margin
        let x1 = width - margin
        let y0 = margin
        let y1 = height - margin
        guard x1 > x0, y1 > y0 else { return Float.greatestFiniteMagnitude }
        // 範囲外を読まない(margin がずれより小さいとき)
        guard x0 - dx >= 0, x1 - dx <= width, y0 - dy >= 0, y1 - dy <= height else {
            return Float.greatestFiniteMagnitude
        }
        var sum: Float = 0
        cur.withUnsafeBufferPointer { c in
            prev.withUnsafeBufferPointer { p in
                for y in y0..<y1 {
                    let cRow = y * width
                    let pRow = (y - dy) * width - dx
                    for x in x0..<x1 {
                        sum += abs(c[cRow + x] - p[pRow + x] - offset)
                    }
                }
            }
        }
        return sum / Float((x1 - x0) * (y1 - y0))
    }

    private static func halve(_ grid: [Float], width: Int, height: Int) -> [Float] {
        let hw = width / 2
        let hh = height / 2
        var out = [Float](repeating: 0, count: hw * hh)
        for y in 0..<hh {
            for x in 0..<hw {
                let a = grid[(2 * y) * width + 2 * x]
                let b = grid[(2 * y) * width + 2 * x + 1]
                let c = grid[(2 * y + 1) * width + 2 * x]
                let d = grid[(2 * y + 1) * width + 2 * x + 1]
                out[y * hw + x] = (a + b + c + d) * 0.25
            }
        }
        return out
    }

    private static func mean(_ values: [Float]) -> Float {
        guard !values.isEmpty else { return 0 }
        var sum: Float = 0
        for v in values { sum += v }
        return sum / Float(values.count)
    }

    // MARK: - 似た画

    /// 色ヒストグラムの重なり(0...1)と明暗の配置の相関(-1...1)
    static func similarity(_ a: ShotDescriptor, _ b: ShotDescriptor) -> (color: Double, layout: Double) {
        var intersection: Float = 0
        if a.histogram.count == b.histogram.count {
            for i in 0..<a.histogram.count { intersection += min(a.histogram[i], b.histogram[i]) }
        }
        var dot: Float = 0
        if a.layout.count == b.layout.count, !a.layout.isEmpty {
            for i in 0..<a.layout.count { dot += a.layout[i] * b.layout[i] }
            dot /= Float(a.layout.count)
        }
        return (Double(intersection), Double(dot))
    }

    // MARK: - 統計

    /// 並べ替えた配列の q 分位(0...1)。空なら fallback
    static func percentile(_ values: [Double], _ q: Double, fallback: Double) -> Double {
        let finite = values.filter { $0.isFinite }
        guard !finite.isEmpty else { return fallback }
        let sorted = finite.sorted()
        let index = Int((Double(sorted.count - 1) * min(1, max(0, q))).rounded())
        return sorted[min(sorted.count - 1, max(0, index))]
    }
}
