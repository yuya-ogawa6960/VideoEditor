import Foundation
import AVFoundation
import CoreImage
import AudioToolbox

struct ReferenceRhythm {
    var cuts: [Double]
    var brightness: Double
    var warmth: Double
    var saturation: Double
    var rmsDB: Double?
    var seconds: Double

    var interval: Double? {
        guard cuts.count >= 3 else { return nil }
        return ReferenceCaptionRules.median(zip(cuts, cuts.dropFirst()).map { $0.1 - $0.0 })
    }

    var pace: AutoEditPace? {
        guard let gap = interval else { return nil }
        return gap < 2 ? .fast : (gap > 5 ? .slow : .normal)
    }

    static func cutTimes(_ samples: [(Double, [UInt8])]) -> [Double] {
        var result = [Double]()
        for (a,b) in zip(samples, samples.dropFirst()) {
            guard b.0 > a.0, b.0 - a.0 < 0.55,
            a.1.count == b.1.count, !a.1.isEmpty else { continue }
            var changed = 0
            var distance = 0
            for i in a.1.indices {
                let d = abs(Int(a.1[i]) - Int(b.1[i]))
                if d > 35 { changed += 1 }
                distance += d
            }
            if changed * 100 > a.1.count * 58, distance > a.1.count * 44,
            b.0 - (result.last ?? -1) >= 0.5 {
                result.append(b.0)
            }
        }
        return result
    }

    static func gain(_ luma: Double, _ redBlue: Double, _ chroma: Double) -> [Double] {
        // 完成画面の測定値から弱い補正候補を作る。元の設定値とは異なる。
        [min(0.06,max(-0.06,(luma - 0.5) * 0.25)),
            min(0.12,max(-0.12,redBlue * 0.5)),
            min(1.12,max(0.88,1 + (chroma - 0.20) * 0.5))]
    }

    static func rms(sum: Double, count: Int) -> Double? {
        guard count > 0, sum.isFinite, sum >= 0 else { return nil }
        return max(-96,10 * log10(max(sum / Double(count),1e-10)))
    }
}

actor ReferenceRhythmReader {
    func analyze(_ file: ReferenceMovieFile, duration: Double,
        progress: @escaping @MainActor (Double) -> Void) async throws -> ReferenceRhythm? {
        let asset = AVURLAsset(url: file.url)
        let seconds = min(duration,60)
        guard seconds.isFinite, seconds > 0 else { return nil }
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 160,height: 160)
        let tolerance = CMTime(seconds: 0.09,preferredTimescale: 600)
        gen.requestedTimeToleranceAfter = tolerance
        gen.requestedTimeToleranceBefore = tolerance
        let ctx = CIContext(options: [.cacheIntermediates:false])
        let space = CGColorSpaceCreateDeviceRGB()
        var samples = [(Double,[UInt8])]()
        var luma = [Double](), warmth = [Double](), chroma = [Double]()
        let count = Int(ceil(seconds * 4))
        for i in 0..<count {
            try Task.checkCancellation()
            await progress(Double(i) / Double(count) * 0.92)
            let t = CMTime(seconds: Double(i) * 0.25, preferredTimescale: 600)
            guard let frame = try? await gen.image(at:t) else { continue }
            let time = frame.actualTime.seconds
            guard time.isFinite, time > (samples.last?.0 ?? -1) else { continue }
            let image = CIImage(cgImage: frame.image)
            let small = image.transformed(by: CGAffineTransform(
                    scaleX: 16 / image.extent.width,y: 12 / image.extent.height))
            var bytes = [UInt8](repeating:0,count:16*12*4)
            bytes.withUnsafeMutableBytes { raw in
                if let ptr = raw.baseAddress {
                    ctx.render(small,toBitmap:ptr,rowBytes:64,
                        bounds:CGRect(x:0,y:0,width:16,height:12),format:.RGBA8,colorSpace:space)
                }
            }
            var rgb = [UInt8]()
            var y = 0.0, w = 0.0, c = 0.0
            for j in stride(from:0,to:bytes.count,by:4) {
                let r = Int(bytes[j]), g = Int(bytes[j+1]), b = Int(bytes[j+2])
                rgb.append(contentsOf:bytes[j...j+2])
                y += Double(r + 2*g + b) / 4
                w += Double(r-b)
                c += Double(max(r,g,b)-min(r,g,b))
            }
            samples.append((time,rgb))
            let n = 192.0 * 255
            luma.append(y/n)
            warmth.append(w/n)
            chroma.append(c/n)
        }
        try Task.checkCancellation()
        guard samples.count >= 3 else { return nil }
        let median: ([Double]) -> Double = ReferenceCaptionRules.median
        let gain = ReferenceRhythm.gain(median(luma),median(warmth),median(chroma))
        let db = try? await audio(asset, seconds:seconds)
        try Task.checkCancellation()
        return ReferenceRhythm(cuts:ReferenceRhythm.cutTimes(samples),
            brightness:gain[0], warmth:gain[1], saturation:gain[2], rmsDB:db, seconds:seconds)
    }

    private func audio(_ asset: AVAsset, seconds: Double) async throws -> Double? {
        guard let track = try await asset.loadTracks(withMediaType:.audio).first else { return nil }
        let reader = try AVAssetReader(asset:asset)
        reader.timeRange = CMTimeRange(start:.zero,duration:CMTime(seconds:seconds,preferredTimescale:600))
        let output = AVAssetReaderTrackOutput(track:track,outputSettings:[
                AVFormatIDKey:kAudioFormatLinearPCM,
                AVLinearPCMBitDepthKey:16,
                AVLinearPCMIsFloatKey:false,
                AVLinearPCMIsBigEndianKey:false,
                AVLinearPCMIsNonInterleaved:false
            ])
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }
        defer { reader.cancelReading() }
        var sum = 0.0, count = 0
        while let buffer = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { return nil }
            let size = CMBlockBufferGetDataLength(block)
            guard size > 0, size % 2 == 0 else { continue }
            var values = [Int16](repeating:0,count:size/2)
            let status = values.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) -> OSStatus in
                CMBlockBufferCopyDataBytes(block, atOffset:0, dataLength:size, destination:raw.baseAddress!)
            }
            guard status == 0 else { return nil }
            for v in values {
                let x = Double(v)/32768
                sum += x*x
            }
            count += values.count
        }
        guard reader.status == .completed else { return nil }
        return ReferenceRhythm.rms(sum:sum,count:count)
    }
}
