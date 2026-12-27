import Foundation
import Accelerate

/// 音の計算の部品(Accelerate)。SoundCleanCore は、ここだけを通して計算する
enum SoundMath {
    typealias In = UnsafePointer<Float>
    typealias Out = UnsafeMutablePointer<Float>

    static func add(_ a: In, _ b: In, _ out: Out, _ n: Int) { vDSP_vadd(a, 1, b, 1, out, 1, vDSP_Length(n)) }
    static func subtract(_ a: In, _ b: In, _ out: Out, _ n: Int) { vDSP_vsub(b, 1, a, 1, out, 1, vDSP_Length(n)) }
    static func multiply(_ a: In, _ b: In, _ out: Out, _ n: Int) { vDSP_vmul(a, 1, b, 1, out, 1, vDSP_Length(n)) }
    static func scale(_ a: In, _ s: Float, _ out: Out, _ n: Int) {
        var s = s
        vDSP_vsmul(a, 1, &s, out, 1, vDSP_Length(n))
    }
    /// out = a × s + b
    static func scaleAdd(_ a: In, _ s: Float, _ b: Float, _ out: Out, _ n: Int) {
        var s = s, b = b
        vDSP_vsmsa(a, 1, &s, &b, out, 1, vDSP_Length(n))
    }
    /// out = a × b + c
    static func multiplyAdd(_ a: In, _ b: In, _ c: In, _ out: Out, _ n: Int) {
        vDSP_vma(a, 1, b, 1, c, 1, out, 1, vDSP_Length(n))
    }
    static func clip(_ a: In, _ low: Float, _ high: Float, _ out: Out, _ n: Int) {
        var low = low, high = high
        vDSP_vclip(a, 1, &low, &high, out, 1, vDSP_Length(n))
    }
    static func maximum(_ a: In, _ b: In, _ out: Out, _ n: Int) { vDSP_vmax(a, 1, b, 1, out, 1, vDSP_Length(n)) }
    /// out[i] = a[i] … a[i + width - 1] の和(a は n + width - 1 個)
    static func slidingSum(_ a: In, _ width: Int, _ out: Out, _ n: Int) {
        vDSP_vswsum(a, 1, out, 1, vDSP_Length(n), vDSP_Length(width))
    }
    static func sum(_ a: In, _ n: Int) -> Float {
        var s: Float = 0
        vDSP_sve(a, 1, &s, vDSP_Length(n))
        return s
    }
    static func dot(_ a: In, _ b: In, _ n: Int) -> Float {
        var s: Float = 0
        vDSP_dotpr(a, 1, b, 1, &s, vDSP_Length(n))
        return s
    }
    static func peak(_ a: In, _ n: Int) -> Float {
        var s: Float = 0
        vDSP_maxmgv(a, 1, &s, vDSP_Length(n))
        return s
    }
    static func sort(_ a: Out, _ n: Int) { vDSP_vsort(a, vDSP_Length(n), 1) }
    /// out = re² + im²
    static func power(_ re: Out, _ im: Out, _ out: Out, _ n: Int) {
        var split = DSPSplitComplex(realp: re, imagp: im)
        vDSP_zvmags(&split, 1, out, 1, vDSP_Length(n))
    }
    /// out[k] = x[k × step] … の filter との和。x は (count - 1) × step + filter の長さ 個
    static func decimate(_ x: In, step: Int, filter: [Float], _ out: Out, _ count: Int) {
        vDSP_desamp(x, vDSP_Stride(step), filter, out, vDSP_Length(count), vDSP_Length(filter.count))
    }
    /// out[i] = a[i] × (from + step × i)
    static func fade(_ a: In, from: Float, step: Float, _ out: Out, _ n: Int) {
        var from = from, step = step
        vDSP_vrampmul(a, 1, &from, &step, out, 1, vDSP_Length(n))
    }
    /// cos / sin(start + step × i)
    static func wave(start: Float, step: Float, _ cos: Out, _ sin: Out, _ n: Int) {
        let phase = Out.allocate(capacity: n)
        defer { phase.deallocate() }
        var start = start, step = step
        vDSP_vramp(&start, &step, phase, 1, vDSP_Length(n))
        var count = Int32(n)
        vvsincosf(sin, cos, phase, &count)
    }
}

/// 実数の FFT。前向きの結果は DFT の 2 倍、re[0] = 直流・im[0] = いちばん上。inverse(forward(x)) = x
final class SoundFFT {
    let size: Int
    let half: Int
    private let log2n: vDSP_Length
    private let setup: FFTSetup

    init?(size: Int) {
        let bits = vDSP_Length(log2(Double(size)).rounded())
        guard size >= 16, 1 << bits == size, let made = vDSP_create_fftsetup(bits, FFTRadix(kFFTRadix2)) else { return nil }
        self.size = size
        half = size / 2
        log2n = bits
        setup = made
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    func forward(_ x: UnsafePointer<Float>, _ re: UnsafeMutablePointer<Float>, _ im: UnsafeMutablePointer<Float>) {
        var split = DSPSplitComplex(realp: re, imagp: im)
        x.withMemoryRebound(to: DSPComplex.self, capacity: half) {
            vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half))
        }
        vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
    }

    /// re / im は上書きされる
    func inverse(_ re: UnsafeMutablePointer<Float>, _ im: UnsafeMutablePointer<Float>, _ out: UnsafeMutablePointer<Float>) {
        var split = DSPSplitComplex(realp: re, imagp: im)
        vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_INVERSE))
        out.withMemoryRebound(to: DSPComplex.self, capacity: half) {
            vDSP_ztoc(&split, 1, $0, 2, vDSP_Length(half))
        }
        SoundMath.scale(out, 1 / Float(2 * size), out, size)
    }
}
