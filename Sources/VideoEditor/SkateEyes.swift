import Foundation

// =====================================================================
// SkateEyes.swift — スケボー・スノボの動画の絵から、滑っている場面を探す
//
// 会場に大きな音楽が流れている・風が強い・遠くから撮ったときは、板の音が聞こえない。そこで 1 秒に 12 コマを見て、
// カメラの動きを打ち消したあとに、まだ動いている所の広さを測る。滑っている人が近くを通ると広くなり、
// 待っている間は狭くなる。カメラを大きく振っている間と、床を向いてぼけている間は数えない。
// 計算は端末の中だけで終わる。時刻は、調べた範囲の先頭からの秒。
// =====================================================================

enum SkateEyes {
    /// 1 秒に調べるコマ数
    static let fps = 12.0

    /// 1 マス(1/12 秒)に見えたもの
    struct Look: Equatable {
        /// カメラの動きを打ち消しても、まだ動いている所の広さ(画面に対する割合)
        var area = 0.0
        /// カメラの速さ(1/12 秒に動いた、画面に対する割合)
        var speed = 0.0
        /// ピント(大きいほどはっきり)
        var sharp = 0.0
        /// area のうち、カメラが 1 マスより小さく動いたことで説明できる広さ(物の輪郭のちらつき)
        var sway = 0.0
    }

    /// 作品全体でそろえるための基準
    struct Reference: Equatable {
        /// はっきり写っている所のピント
        var sharp: Double
        /// 近くを滑っているときの、動きの広さ
        var level: Double
        /// だれも滑っていないときの、動きの広さ(全部の素材で)
        var quiet = Double.infinity
    }

    /// 滑っている人が見えている 1 回分
    struct Pass: Equatable {
        var start: Double
        var end: Double
        /// 動きがいちばん集まっている所(技のあたり)
        var coreStart: Double
        var coreEnd: Double
        /// 0...1。大きく、はっきり写っているほど高い
        var score: Double
        /// 後ろから追いかけて撮った動画で、いちばん動いた所(滑っている人は、ずっと見えている)
        var isRide = false
        /// 滑り終わったあとにカメラを戻した所など、カメラだけが動いた(人は写っていない)
        var isCamera = false
    }

    // MARK: - コマを受け取る

    /// 縮めたコマ(4×4 画素を平均した明るさの格子)を順に受け取って、マスごとの値にする
    final class Meter {
        private var cells: [Look?]
        private var previous: (grid: [Float], width: Int, height: Int, time: Double)?
        /// 絵の濃さ(明るさのばらつき)。夜や逆光の薄い絵でも、同じように動きを拾うために使う
        private var spread: Double?
        private var spreads: [Double] = []

        init(seconds: Double) {
            cells = [Look?](repeating: nil, count: max(1, Int((max(0, seconds) * SkateEyes.fps).rounded(.up))))
        }

        /// time: 調べる範囲の先頭からの秒
        func add(grid: [Float], width: Int, height: Int, sharp: Double, at time: Double) {
            guard width > 0, height > 0, grid.count == width * height, time.isFinite else { return }
            var look = Look(area: 0, speed: 0, sharp: sharp)
            let contrast = SkateEyes.contrast(of: grid)
            let level = spread.map { $0 + 0.08 * (contrast - $0) } ?? contrast
            spread = level
            spreads.append(contrast)
            if let previous, previous.width == width, previous.height == height, time > previous.time {
                let shift = SkateEyes.camera(from: previous.grid, to: grid, width: width, height: height)
                let share = max(0.5, (time - previous.time) * SkateEyes.fps)
                let dx = Double(shift.x) / Double(width)
                let dy = Double(shift.y) / Double(height)
                look.speed = (dx * dx + dy * dy).squareRoot() / share
                let moved = SkateEyes.moving(from: previous.grid, to: grid, width: width, height: height, shift: shift,
                                             line: Float(min(16, max(6, 0.32 * level))))
                look.area = moved.area
                look.sway = moved.sway
            }
            let slot = min(cells.count - 1, max(0, Int(time * SkateEyes.fps + 0.01)))
            // 最初のコマは比べる相手がいない。次のコマの値を使う
            if previous == nil { look.area = -1 }
            if let already = cells[slot], already.area >= 0 {
                if already.area > look.area {
                    look.area = already.area
                    look.sway = already.sway
                }
                look.speed = max(look.speed, already.speed)
                look.sharp = (look.sharp + already.sharp) / 2
            }
            cells[slot] = look
            previous = (grid, width, height, time)
        }

        /// 最後に測ったコマの時刻。まだなら -1
        var reached: Double { previous?.time ?? -1 }

        /// 測れなかったマスは、となりの値で埋める。1 コマも測れなければ空。
        /// 薄い絵はピントの値も小さく出るので、明るい所で撮った素材とまざっても比べられるように、濃さの分を戻す
        var looks: [Look] {
            guard let known = cells.first(where: { ($0?.area ?? -1) >= 0 }), let first = known else { return [] }
            let typical = 50 / max(1, SkateEyes.share(spreads, 0.5))
            let lift = min(6.25, max(1, typical * typical))
            return filled(from: first).map { look in
                var look = look
                look.sharp *= lift
                return look
            }
        }

        private func filled(from first: Look) -> [Look] {
            var last = first
            return cells.map { cell in
                if var cell {
                    if cell.area < 0 {
                        cell.area = first.area
                        cell.sway = first.sway
                        cell.speed = first.speed
                    }
                    last = cell
                }
                return last
            }
        }
    }

    /// 画面全体のずれ(格子のマス)と、明るさの差
    struct Shift {
        var x: Int
        var y: Int
        var offset: Float
    }

    /// カメラの動き。4 分の 1 の粗さで広く探し、半分・元の粗さで 1 マスずつ詰める
    static func camera(from previous: [Float], to current: [Float], width: Int, height: Int) -> Shift {
        let offset = mean(current) - mean(previous)
        var levels: [(old: [Float], new: [Float], width: Int, height: Int)] = [(previous, current, width, height)]
        for _ in 0..<2 {
            guard let last = levels.last, last.width >= 8, last.height >= 8 else { break }
            levels.append((halved(last.old, last.width, last.height), halved(last.new, last.width, last.height),
                           last.width / 2, last.height / 2))
        }
        var x = 0
        var y = 0
        guard let coarse = levels.last else { return Shift(x: 0, y: 0, offset: offset) }
        let reachX = max(2, Int(Double(coarse.width) * 0.4))
        let reachY = max(2, Int(Double(coarse.height) * 0.3))
        var best = Float.greatestFiniteMagnitude
        for dy in -reachY...reachY {
            for dx in -reachX...reachX {
                // 同じくらいなら、動いていない方を選ぶ
                let cost = difference(coarse.old, coarse.new, coarse.width, coarse.height, dx, dy, offset)
                    + 0.05 * Float(abs(dx) + abs(dy))
                if cost < best {
                    best = cost
                    x = dx
                    y = dy
                }
            }
        }
        for level in levels.dropLast().reversed() {
            let centerX = x * 2
            let centerY = y * 2
            x = centerX
            y = centerY
            best = .greatestFiniteMagnitude
            for dy in -1...1 {
                for dx in -1...1 {
                    let cost = difference(level.old, level.new, level.width, level.height, centerX + dx, centerY + dy, offset)
                    if cost < best {
                        best = cost
                        x = centerX + dx
                        y = centerY + dy
                    }
                }
            }
        }
        return Shift(x: x, y: y, offset: offset)
    }

    /// ずらして重なる所だけを比べた、差の平均。大きな差は 40 で止める(動いている人に引っぱられないため)
    private static func difference(_ old: [Float], _ new: [Float], _ width: Int, _ height: Int,
                                   _ dx: Int, _ dy: Int, _ offset: Float) -> Float {
        let left = max(0, dx)
        let right = min(width, width + dx)
        let top = max(0, dy)
        let bottom = min(height, height + dy)
        guard right > left, bottom > top else { return .greatestFiniteMagnitude }
        var sum: Float = 0
        old.withUnsafeBufferPointer { p in
            new.withUnsafeBufferPointer { c in
                for y in top..<bottom {
                    let row = y * width
                    let other = (y - dy) * width - dx
                    for x in left..<right { sum += min(40, abs(c[row + x] - p[other + x] - offset)) }
                }
            }
        }
        return sum / Float((right - left) * (bottom - top))
    }

    /// カメラの動きを打ち消しても合わない所の広さ(0...1)。1 マスまでのずれ(回転・奥行きの差)は、動いたことにしない。
    /// line: 明るさがこれより変わった所を、動いたと数える。
    /// sway: そのうち、前のコマのまわりのマスの明るさの間に収まる所。1 マスより小さなずれで、輪郭がちらついただけ
    static func moving(from previous: [Float], to current: [Float], width: Int, height: Int, shift: Shift,
                       line: Float = 16) -> (area: Double, sway: Double) {
        let unknown: Float = 1_000_000
        var least = [Float](repeating: unknown, count: width * height)
        previous.withUnsafeBufferPointer { p in
            current.withUnsafeBufferPointer { c in
                least.withUnsafeMutableBufferPointer { out in
                    for oy in -1...1 {
                        for ox in -1...1 {
                            let dx = shift.x + ox
                            let dy = shift.y + oy
                            let left = max(0, dx)
                            let right = min(width, width + dx)
                            let top = max(0, dy)
                            let bottom = min(height, height + dy)
                            guard right > left, bottom > top else { continue }
                            for y in top..<bottom {
                                let row = y * width
                                let other = (y - dy) * width - dx
                                for x in left..<right {
                                    let gap = abs(c[row + x] - p[other + x] - shift.offset)
                                    if gap < out[row + x] { out[row + x] = gap }
                                }
                            }
                        }
                    }
                }
            }
        }
        var known = 0
        var moved = 0
        var swayed = 0
        for i in least.indices where least[i] < unknown {
            known += 1
            guard least[i] > line else { continue }
            moved += 1
            var darkest = unknown
            var brightest = -unknown
            for oy in -1...1 {
                for ox in -1...1 {
                    let x = i % width - shift.x - ox
                    let y = i / width - shift.y - oy
                    guard x >= 0, x < width, y >= 0, y < height else { continue }
                    let old = previous[y * width + x]
                    darkest = min(darkest, old)
                    brightest = max(brightest, old)
                }
            }
            let value = current[i] - shift.offset
            if value >= darkest - line, value <= brightest + line { swayed += 1 }
        }
        guard known > 0 else { return (0, 0) }
        return (Double(moved) / Double(known), Double(swayed) / Double(known))
    }

    private static func halved(_ grid: [Float], _ width: Int, _ height: Int) -> [Float] {
        let w = width / 2
        let h = height / 2
        var out = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let top = 2 * y * width + 2 * x
                let bottom = top + width
                out[y * w + x] = (grid[top] + grid[top + 1] + grid[bottom] + grid[bottom + 1]) * 0.25
            }
        }
        return out
    }

    /// 明るさのばらつき(標準偏差)
    static func contrast(of values: [Float]) -> Double {
        guard !values.isEmpty else { return 0 }
        let middle = mean(values)
        var sum: Float = 0
        for value in values { sum += (value - middle) * (value - middle) }
        return Double(sum / Float(values.count)).squareRoot()
    }

    private static func mean(_ values: [Float]) -> Float {
        guard !values.isEmpty else { return 0 }
        var sum: Float = 0
        for value in values { sum += value }
        return sum / Float(values.count)
    }

    // MARK: - 滑っている場面

    /// 作品で使う素材を全部見て決める基準。isTalk: ほとんどの間、人が話している素材か(身ぶりを、遠くで滑っている人と間違えないように)
    static func reference(of all: [[Look]], isTalk: Bool = false) -> Reference {
        let sharp = max(1, share(all.flatMap { $0.map(\.sharp) }, 0.7))
        let values = all.map { movement(of: $0, sharp: sharp) }
        let level = values.map { share($0, 0.98) }.max() ?? 0
        // ほとんど動きの無い素材(待っているだけ など)で、小さな揺れを技にしない。遠くで小さく滑っている人は、残す
        return Reference(sharp: sharp, level: max(isTalk ? 0.04 : 0.02, level), quiet: share(values.flatMap { $0 }, 0.25))
    }

    /// 動きの広さ。大きく振っている間と、ぼけている間は 0 に近づける
    static func movement(of looks: [Look], sharp: Double) -> [Double] {
        let speed = smoothed(looks.map(\.speed), 2)
        let focus = smoothed(looks.map(\.sharp), 2)
        var values = [Double](repeating: 0, count: looks.count)
        for i in looks.indices {
            let still = unit((0.24 - speed[i]) / 0.10)
            let clear = unit((focus[i] / max(1, sharp) - 0.12) / 0.25)
            values[i] = looks[i].area * still * clear
        }
        return smoothed(values, 3)
    }

    /// だれも滑っていないときの、動きの広さ。短い動画は、技だけでいっぱいになるので、ほかの素材も見て決める
    /// (後ろから追いかけて撮った、ずっと動いている動画は別)
    private static func quiet(_ values: [Double], reference: Reference) -> Double {
        let own = share(values, 0.25)
        guard Double(values.count) < 12 * fps, share(values, 0.1) <= 0.35 * share(values, 0.98) else { return own }
        return min(own, reference.quiet, 0.25 * reference.level)
    }

    /// 動きがこれより大きい所を、人が滑っている所の候補にする
    private static func need(_ values: [Double], reference: Reference) -> Double {
        max(0.004, 2.2 * quiet(values, reference: reference), 0.3 * share(values, 0.98), 0.18 * reference.level)
    }

    /// from〜to の動きのうち、part の割合が終わる時刻
    static func moment(_ part: Double, in values: [Double], from: Double, to: Double) -> Double {
        let first = max(0, Int((from * fps).rounded()))
        let end = min(values.count, Int((to * fps).rounded()))
        guard end > first else { return from }
        let goal = part * values[first..<end].reduce(0, +)
        var sum = 0.0
        for i in first..<end {
            if sum >= goal { return Double(i) / fps }
            sum += values[i]
        }
        return Double(end) / fps
    }

    /// 着地のときに、絵の中でだれも動いていない音を除く(滑り終わったあとの歓声や、話し始めの声を、技と間違えないため)。
    /// 遠くの小さな人は絵では分からないので、同じ素材のほかの技が、絵でも確かめられたときだけ
    static func heard(_ sounds: [SkateSound.Try], looks: [Look], reference: Reference) -> [SkateSound.Try] {
        guard sounds.count > 1, looks.count >= 6, reference.level > 0 else { return sounds }
        let values = movement(of: looks, sharp: reference.sharp)
        let line = 0.4 * need(values, reference: reference)
        /// 着地のあたりの動きの広さ。カメラを大きく振っている・ぼけていて分からないときは nil
        func moves(at time: Double) -> Double? {
            let first = max(0, Int(((time - 0.1) * fps).rounded()))
            let end = min(looks.count, Int(((time + 0.4) * fps).rounded()))
            guard end - first >= 3 else { return nil }
            let dim = looks[first..<end].filter { $0.speed > 0.14 || $0.sharp < 0.35 * reference.sharp }.count
            guard Double(dim) <= 0.4 * Double(end - first) else { return nil }
            return values[first..<end].reduce(0, +) / Double(end - first)
        }
        let moved = sounds.map { moves(at: $0.landing) }
        guard moved.contains(where: { ($0 ?? 0) >= 2 * line }) else { return sounds }
        return zip(sounds, moved).filter { ($0.1 ?? line) >= line }.map { $0.0 }
    }

    /// first..<end の動きのうち、カメラの小さな動きでは説明できない割合(動きの広い 6 マスで比べる)
    private static func solid(_ looks: [Look], pan: [Double], from first: Int, to end: Int) -> Double {
        let used = (first..<end).filter { pan[$0] < 0.15 }.map { looks[$0] }
        let all = used.map(\.area).sorted(by: >).prefix(6).reduce(0, +)
        let real = used.map { $0.area - $0.sway }.sorted(by: >).prefix(6).reduce(0, +)
        return all > 0 ? real / all : 1
    }

    /// 動きの大きい所を 1 回分ずつに分ける。カメラだけが動いた所(isCamera)も入る
    static func passes(in looks: [Look], reference: Reference) -> [Pass] {
        let n = looks.count
        guard n >= 6, reference.level > 0 else { return [] }
        let values = movement(of: looks, sharp: reference.sharp)
        let pan = smoothed(looks.map(\.speed), 2)
        let quiet = Self.quiet(values, reference: reference)
        let need = Self.need(values, reference: reference)
        let gap = Int(0.7 * fps)

        // 動きの大きい所から順に、小さくなるまでを 1 回分にする
        struct Span {
            var first: Int
            var last: Int
            var peak: Int
        }
        var used = [Bool](repeating: false, count: n)
        var found: [Span] = []
        while found.count < 200 {
            var peak = -1
            for i in 0..<n where !used[i] && (peak < 0 || values[i] > values[peak]) { peak = i }
            guard peak >= 0, values[peak] >= need else { break }
            let line = max(0.4 * values[peak], 1.3 * quiet)
            func edge(_ step: Int) -> Int {
                var last = peak
                var i = peak
                var low = 0
                while i + step >= 0, i + step < n, !used[i + step] {
                    i += step
                    // カメラを大きく振った所は、場面の切れ目
                    if pan[i] > 0.2 { break }
                    if values[i] >= line {
                        last = i
                        low = 0
                    } else {
                        low += 1
                        if low > gap { break }
                    }
                }
                return last
            }
            let span = Span(first: edge(-1), last: edge(1), peak: peak)
            for i in span.first...span.last { used[i] = true }
            found.append(span)
        }
        found.sort { $0.first < $1.first }

        // すぐ隣で、間にカメラの大きな振りが無ければ、同じ 1 回
        var joined: [Span] = []
        for span in found {
            if let last = joined.last, span.first - last.last <= Int(0.6 * fps),
               !(last.last...max(last.last, span.first)).contains(where: { pan[$0] > 0.2 }),
               Double(span.last - last.first) / fps <= 6 {
                joined[joined.count - 1] = Span(first: last.first, last: max(last.last, span.last),
                                                peak: values[last.peak] >= values[span.peak] ? last.peak : span.peak)
            } else {
                joined.append(span)
            }
        }
        var result: [Pass] = []
        var solids: [Double] = []
        for span in joined where span.last + 1 - span.first >= 4 {
            let count = span.last + 1 - span.first
            var focus = 0.0
            for i in span.first...span.last { focus += looks[i].sharp }
            let clear = unit(focus / Double(count) / reference.sharp / 0.55)
            let length = Double(count) / fps
            let core = busiest(values, from: span.first, to: span.last + 1, seconds: min(2.4, max(1.2, 0.5 * length)))
            result.append(Pass(start: Double(span.first) / fps, end: Double(span.last + 1) / fps,
                               coreStart: Double(core.lowerBound) / fps, coreEnd: Double(core.upperBound) / fps,
                               score: unit(values[span.peak] / reference.level) * clear * min(1, length / 0.8)))
            solids.append(solid(looks, pan: pan, from: span.first, to: span.last + 1))
        }
        // 人が小さく写る動画・カメラがずっと動く動画では、どの回も割合が低い。同じ動画の、動きの大きい回と比べて決める
        let strongest = result.map(\.score).max() ?? 0
        let best = result.indices.filter { result[$0].score >= 0.5 * strongest }.map { solids[$0] }.max() ?? 1
        let line = min(0.45, max(0.2, 0.55 * best))
        for i in result.indices { result[i].isCamera = solids[i] < line }
        guard !result.contains(where: { !$0.isCamera }) else { return result }
        return result + rides(values, floor: share(values, 0.25), travel: share(pan, 0.5), level: reference.level)
    }

    /// 見えている範囲の端が、ぼけている・カメラを大きく振っている途中なら、はっきり写る所まで縮める(技のあたりは縮めない)。
    /// before・after: その外側で、はっきり写っている長さ(秒)
    static func tidied(_ pass: Pass, looks: [Look], reference: Reference) -> (start: Double, end: Double, before: Double, after: Double) {
        let n = looks.count
        guard n > 0 else { return (pass.start, pass.end, 0, 0) }
        var first = min(n - 1, max(0, Int((pass.start * fps).rounded())))
        var end = min(n, max(first + 1, Int((pass.end * fps).rounded())))
        let coreFirst = Int((pass.coreStart * fps).rounded())
        let coreEnd = Int((pass.coreEnd * fps).rounded())
        let line = 0.35 * reference.sharp
        for _ in 0..<6 {
            if first + 1 < coreFirst, looks[first].sharp < line || looks[first].speed > 0.15 { first += 1 }
            if end - 2 >= coreEnd, looks[end - 1].sharp < line || looks[end - 1].speed > 0.15 { end -= 1 }
        }
        func clear(from place: Int, step: Int) -> Double {
            var count = 0
            while count < 10 {
                let i = place + step * (count + 1)
                guard looks.indices.contains(i), looks[i].sharp >= line, looks[i].speed <= 0.12 else { break }
                count += 1
            }
            return Double(count) / fps
        }
        return (Double(first) / fps, Double(end) / fps, clear(from: first, step: -1), clear(from: end - 1, step: 1))
    }

    /// 後ろから追いかけて撮った動画は、画面全体がずっと動いていて、山が見つからない。6 秒ごとに、いちばん動いた所を選ぶ
    /// travel: カメラの動く速さ。手持ちで待っているだけの動画では、どちらも小さい
    private static func rides(_ values: [Double], floor: Double, travel: Double, level: Double) -> [Pass] {
        guard floor >= 0.25 * level, floor > 0.03 || (floor > 0.004 && travel > 0.045) else { return [] }
        let seconds = Double(values.count) / fps
        let count = max(1, Int((seconds / 6).rounded(.down)))
        return (0..<count).map { k in
            let first = values.count * k / count
            let last = values.count * (k + 1) / count
            let core = busiest(values, from: first, to: last, seconds: min(2, 0.6 * Double(last - first) / fps))
            var sum = 0.0
            for i in core { sum += values[i] }
            let power = unit(sum / Double(max(1, core.count)) / level)
            return Pass(start: max(0, Double(core.lowerBound) / fps - 0.8), end: min(seconds, Double(core.upperBound) / fps + 0.8),
                        coreStart: Double(core.lowerBound) / fps, coreEnd: Double(core.upperBound) / fps,
                        score: 0.42 + 0.3 * power, isRide: true)
        }
    }

    /// first〜last の中で、動きの合計がいちばん大きい、seconds 秒の範囲
    private static func busiest(_ values: [Double], from first: Int, to last: Int, seconds: Double) -> Range<Int> {
        let size = max(1, Int((seconds * fps).rounded()))
        guard last - first > size else { return first..<min(values.count, max(first + 1, first + size)) }
        var sum = 0.0
        for i in first..<(first + size) { sum += values[i] }
        var best = sum
        var start = first
        for i in (first + 1)...(last - size) {
            sum += values[i + size - 1] - values[i - 1]
            if sum > best {
                best = sum
                start = i
            }
        }
        return start..<(start + size)
    }

    /// 大きく振っていない・ぼけていない所(長さが足りないときに使う)
    static func calmParts(in looks: [Look], reference: Reference) -> [(start: Double, end: Double)] {
        let speed = smoothed(looks.map(\.speed), 3)
        let focus = smoothed(looks.map(\.sharp), 3)
        var result: [(start: Double, end: Double)] = []
        var first: Int?
        for i in 0...looks.count {
            let isCalm = i < looks.count && speed[i] < 0.07 && focus[i] > 0.35 * reference.sharp
            if isCalm {
                if first == nil { first = i }
            } else if let start = first {
                if i - start >= Int(fps) { result.append((Double(start) / fps, Double(i) / fps)) }
                first = nil
            }
        }
        return result
    }

    // MARK: - 計算の部品

    private static func unit(_ value: Double) -> Double { value.isFinite ? min(1, max(0, value)) : 0 }

    /// 小さい方から share の所の値
    static func share(_ values: [Double], _ share: Double) -> Double {
        let sorted = values.sorted()
        return sorted.isEmpty ? 0 : sorted[Int(share * Double(sorted.count - 1))]
    }

    /// 前後 reach マスの平均
    private static func smoothed(_ values: [Double], _ reach: Int) -> [Double] {
        var totals = [0.0]
        totals.reserveCapacity(values.count + 1)
        for value in values { totals.append(totals[totals.count - 1] + value) }
        return values.indices.map { i in
            let lower = max(0, i - reach)
            let upper = min(values.count, i + reach + 1)
            return (totals[upper] - totals[lower]) / Double(upper - lower)
        }
    }
}

// MARK: - 絵と音を合わせる

/// 絵から見つけた場面と、音から見つけた技を合わせて、挑戦と短い場面にする
enum SkateFinder {
    struct Found {
        var tries: [SkateSound.Try] = []
        var scenes: [SkatePlan.Scene] = []
    }

    /// これより低い場面は、挑戦ではなく、短い場面に使う
    static let clearEnough = 0.42
    /// 技の音がはっきり聞こえる素材では、音の無い動きは、これより高いときだけ挑戦にする
    /// (前は、滑り終わってカメラを戻しただけの、だれもいない場面が入ることがあった)
    static let clearAlone = 0.66
    /// これより弱い音は、曲の太鼓や足音かもしれない
    static let loudEnough = 0.4

    /// 聞こえた技が、その 1 回分の動きの間にあるか。弱い音は、着地のときに、滑っている人が見えているときだけ
    private static func belongs(_ sound: SkateSound.Try, to pass: SkateEyes.Pass) -> Bool {
        if sound.score >= loudEnough || pass.isRide { return sound.landing >= pass.start - 0.3 && sound.landing <= pass.end + 0.5 }
        return sound.landing >= pass.start + 0.1 && sound.landing <= pass.end
    }

    /// sounds: 音から見つけた技。looks が空(絵が読めない)なら、音だけで決める
    static func find(looks: [SkateEyes.Look], reference: SkateEyes.Reference, sounds: [SkateSound.Try]) -> Found {
        let spans = SkateEyes.passes(in: looks, reference: reference)
        // カメラだけが動いた所には、だれも写っていない
        let passes = spans.filter { !$0.isCamera }
        var sounds = SkateEyes.heard(sounds, looks: looks, reference: reference)
        func isRiding(_ sound: SkateSound.Try) -> Bool { passes.contains { belongs(sound, to: $0) } }
        if sounds.contains(where: isRiding) {
            // その間の音(話し始めた声など)も使わない。人が遠くて、どの技も絵では確かめられない素材では、音を信じる
            sounds = sounds.filter { sound in
                isRiding(sound) || !spans.contains { $0.isCamera && sound.landing >= $0.start && sound.landing <= $0.end + 0.1 }
            }
        }
        let values = SkateEyes.movement(of: looks, sharp: reference.sharp)
        var found = Found()
        var used = Set<Int>()
        // 絵の 1 回分ごとの、その間に聞こえた技
        let matches = passes.map { pass -> [Int] in
            guard pass.score >= clearEnough else { return [] }
            let heard = sounds.indices.filter { !used.contains($0) && belongs(sounds[$0], to: pass) }
            used.formUnion(heard)
            return heard
        }
        func isNext(_ a: SkateEyes.Pass, _ b: SkateEyes.Pass) -> Bool { abs(a.start - b.end) < 0.45 || abs(b.start - a.end) < 0.45 }
        let isHeard = matches.filter { heard in heard.contains { sounds[$0].score >= loudEnough } }.count >= 2
        for (pass, heard) in zip(passes, matches) {
            guard pass.score >= (heard.isEmpty && isHeard ? clearAlone : clearEnough) else {
                // 短くて弱い動きは、手前を横切った物などが多い。
                // はっきりした動きのすぐ前後は、同じ人が入ってくる・出ていく所(それだけ見せると、人が端で消える場面になる)
                let isEdge = passes.contains { $0.score >= clearEnough && isNext(pass, $0) }
                if pass.end - pass.start >= 1.5, !isEdge {
                    found.scenes.append(SkatePlan.Scene(start: pass.start, end: pass.end, score: 0.3 + 0.5 * pass.score))
                }
                continue
            }
            // 音で分かった技のすぐ前後で、何も聞こえない動きは、同じ人が入ってくる・出ていく所か、カメラを戻している所
            if heard.isEmpty, zip(passes, matches).contains(where: { !$0.1.isEmpty && isNext(pass, $0.0) }) { continue }
            let seen = SkateEyes.tidied(pass, looks: looks, reference: reference)
            if heard.isEmpty {
                // 音で分からないときは、決まったか転んだかを決めつけない
                let inset = min(0.25, 0.2 * (pass.coreEnd - pass.coreStart))
                found.tries.append(SkateSound.Try(pop: pass.coreStart + inset, landing: pass.coreEnd - inset,
                                                  score: 0.85 * pass.score, made: 0.5, seenFrom: seen.start, seenTo: seen.end,
                                                  movesFrom: SkateEyes.moment(0.2, in: values, from: seen.start, to: seen.end),
                                                  movesTo: SkateEyes.moment(0.85, in: values, from: seen.start, to: seen.end),
                                                  clearBefore: seen.before, clearAfter: seen.after, isRough: true))
            }
            for index in heard {
                var item = sounds[index]
                item.score = 1 - (1 - item.score) * (1 - 0.8 * pass.score)
                item.seenFrom = min(seen.start, item.pop)
                item.seenTo = max(seen.end, item.landing)
                item.clearBefore = seen.before
                item.clearAfter = seen.after
                found.tries.append(item)
            }
        }
        let isSeen = passes.contains { $0.score >= clearEnough && !$0.isRide }
        for index in sounds.indices where !used.contains(index) {
            var item = sounds[index]
            if isSeen, item.score < loudEnough { continue }
            // 絵では動きが見えなかった音は、別の人の技や、物音かもしれない
            if !passes.isEmpty { item.score *= 0.7 }
            found.tries.append(item)
        }
        found.tries.sort { $0.pop < $1.pop }
        // 撮るのをやめたのは、決まったからのことが多い
        if found.tries.count > 1 { found.tries[found.tries.count - 1].isLast = true }
        for part in SkateEyes.calmParts(in: looks, reference: reference) {
            found.scenes.append(SkatePlan.Scene(start: part.start, end: part.end, score: SkatePlan.spare))
        }
        return found
    }
}
