import XCTest
@testable import VideoEditor

/// 1 つの音をずっと伸ばしたときに、電源の音とまちがえないか(12 音 × 4 オクターブ)
final class ScanTests: XCTestCase {
    func testEverySemitone() throws {
        let rate = 48_000.0, seconds = 9.0, n = Int(rate * seconds)
        var wrong = 0
        for tuning in [440.0, 442.0] {
            for midi in 36...84 {
                let f = tuning * pow(2, Double(midi - 69) / 12)
                var dice = SoundCleanTests.Dice(state: UInt64(midi))
                var x = (0..<n).map { i -> Float in
                    let p = 2 * Double.pi * f * Double(i) / rate
                    return Float(0.05 * (sin(p) + 0.4 * sin(2 * p) + 0.2 * sin(3 * p)) + 0.0006 * dice.normal())
                }
                let listener = HumListener(rate: rate, channels: 1)
                x.withUnsafeMutableBufferPointer { p in
                    var at = 0
                    while at < n { let k = min(32_768, n - at); listener.push([p.baseAddress! + at], k); at += k }
                }
                let found = try listener.find().map(\.line.frequency)
                if !found.isEmpty { wrong += 1; print("LAB scan \(tuning) midi \(midi) \(f): \(found)") }
            }
        }
        print("LAB scan wrong \(wrong)")
    }
}
