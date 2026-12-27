import Foundation
#if canImport(Glibc)
import Glibc
#endif

enum SoundMath {
    typealias In = UnsafePointer<Float>
    typealias Out = UnsafeMutablePointer<Float>
    static func add(_ a: In, _ b: In, _ out: Out, _ n: Int) { for i in 0..<n { out[i] = a[i] + b[i] } }
    static func subtract(_ a: In, _ b: In, _ out: Out, _ n: Int) { for i in 0..<n { out[i] = a[i] - b[i] } }
    static func multiply(_ a: In, _ b: In, _ out: Out, _ n: Int) { for i in 0..<n { out[i] = a[i] * b[i] } }
    static func scale(_ a: In, _ s: Float, _ out: Out, _ n: Int) { for i in 0..<n { out[i] = a[i] * s } }
    static func scaleAdd(_ a: In, _ s: Float, _ b: Float, _ out: Out, _ n: Int) { for i in 0..<n { out[i] = a[i] * s + b } }
    static func multiplyAdd(_ a: In, _ b: In, _ c: In, _ out: Out, _ n: Int) { for i in 0..<n { out[i] = a[i] * b[i] + c[i] } }
    static func clip(_ a: In, _ low: Float, _ high: Float, _ out: Out, _ n: Int) { for i in 0..<n { out[i] = min(high, max(low, a[i])) } }
    static func maximum(_ a: In, _ b: In, _ out: Out, _ n: Int) { for i in 0..<n { out[i] = max(a[i], b[i]) } }
    static func slidingSum(_ a: In, _ width: Int, _ out: Out, _ n: Int) {
        for i in 0..<n { var s: Float = 0; for j in 0..<width { s += a[i + j] }; out[i] = s }
    }
    static func sum(_ a: In, _ n: Int) -> Float { var s: Float = 0; for i in 0..<n { s += a[i] }; return s }
    static func dot(_ a: In, _ b: In, _ n: Int) -> Float { var s: Float = 0; for i in 0..<n { s += a[i] * b[i] }; return s }
    static func peak(_ a: In, _ n: Int) -> Float { var s: Float = 0; for i in 0..<n { s = max(s, abs(a[i])) }; return s }
    static func sort(_ a: Out, _ n: Int) { var b = UnsafeMutableBufferPointer(start: a, count: n); b.sort() }
    static func power(_ re: Out, _ im: Out, _ out: Out, _ n: Int) { for i in 0..<n { out[i] = re[i] * re[i] + im[i] * im[i] } }
    static func decimate(_ x: In, step: Int, filter: [Float], _ out: Out, _ count: Int) {
        for k in 0..<count { var s: Float = 0; for p in 0..<filter.count { s += x[k * step + p] * filter[p] }; out[k] = s }
    }
    static func fade(_ a: In, from: Float, step: Float, _ out: Out, _ n: Int) { for i in 0..<n { out[i] = a[i] * (from + step * Float(i)) } }
    static func wave(start: Float, step: Float, _ cos: Out, _ sin: Out, _ n: Int) {
        for i in 0..<n { let p = start + step * Float(i); cos[i] = cosf(p); sin[i] = sinf(p) }
    }
}

final class SoundFFT {
    let size: Int
    let half: Int
    private var re: [Double], im: [Double]
    private let cosines: [Double], sines: [Double], order: [Int]
    init?(size: Int) {
        guard size >= 16, size & (size - 1) == 0 else { return nil }
        self.size = size; half = size / 2
        re = Array(repeating: 0, count: size); im = re
        cosines = (0..<(size / 2)).map { cos(2 * Double.pi * Double($0) / Double(size)) }
        sines = (0..<(size / 2)).map { sin(2 * Double.pi * Double($0) / Double(size)) }
        let bits = size.trailingZeroBitCount
        order = (0..<size).map { i in var r = 0; for b in 0..<bits where i & (1 << b) != 0 { r |= 1 << (bits - 1 - b) }; return r }
    }
    private func run(_ sign: Double) {
        for i in 0..<size where order[i] > i { re.swapAt(i, order[i]); im.swapAt(i, order[i]) }
        var len = 2
        while len <= size {
            let h = len / 2, step = size / len
            var i = 0
            while i < size {
                for j in 0..<h {
                    let c = cosines[j * step], s = sign * sines[j * step]
                    let a = i + j, b = a + h
                    let x = re[b] * c - im[b] * s, y = re[b] * s + im[b] * c
                    re[b] = re[a] - x; im[b] = im[a] - y; re[a] += x; im[a] += y
                }
                i += len
            }
            len *= 2
        }
    }
    func forward(_ x: UnsafePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ m: UnsafeMutablePointer<Float>) {
        for i in 0..<size { re[i] = Double(x[i]); im[i] = 0 }
        run(-1)
        for k in 0..<half { r[k] = Float(2 * re[k]); m[k] = Float(2 * im[k]) }
        m[0] = Float(2 * re[half])
    }
    func inverse(_ r: UnsafeMutablePointer<Float>, _ m: UnsafeMutablePointer<Float>, _ out: UnsafeMutablePointer<Float>) {
        re[0] = Double(r[0]) / 2; im[0] = 0; re[half] = Double(m[0]) / 2; im[half] = 0
        for k in 1..<half { re[k] = Double(r[k]) / 2; im[k] = Double(m[k]) / 2; re[size - k] = re[k]; im[size - k] = -im[k] }
        run(1)
        for i in 0..<size { out[i] = Float(re[i] / Double(size)) }
    }
}
