import SwiftUI
import AVFoundation
import CoreImage

enum VM2Quality {
    struct Peaks {
        var streak = 0
        var offset = 0
        var first: Int?
        mutating func feed(_ samples: [Float]) {
            guard first == nil else { return }
            for value in samples {
                streak = abs(value) >= 0.999 ? streak + 1 : 0
                offset += 1
                if streak >= 3 { first = offset - streak; return }
            }
        }
    }
    static func outside(_ box: CGRect, _ size: CGSize) -> Bool {
        !CGRect(origin: .zero, size: size).insetBy(dx: -1, dy: -1).contains(box)
    }
    static func dark(_ data: UnsafePointer<UInt8>, width: Int, height: Int, stride: Int) -> Bool {
        guard width > 0, height > 0, stride >= width else { return false }
        for y in Swift.stride(from: 0, to: height, by: max(1,height/36)) {
            for x in Swift.stride(from: 0, to: width, by: max(1,width/64)) {
                if data[y*stride+x] > 22 { return false }
            }
        }
        return true
    }

    static func blackFrame(_ asset: AVAsset, track: AVAssetTrack) throws -> Double? {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw CocoaError(.fileReadUnknown) }
        reader.add(output)
        guard reader.startReading() else { throw CocoaError(.fileReadUnknown) }
        defer { reader.cancelReading() }
        var count = 0
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let image = CMSampleBufferGetImageBuffer(sample),
                  CVPixelBufferGetPlaneCount(image) >= 1,
                  CVPixelBufferLockBaseAddress(image,.readOnly) == kCVReturnSuccess
            else { throw CocoaError(.fileReadUnknown) }
            defer { CVPixelBufferUnlockBaseAddress(image,.readOnly) }
            guard let base = CVPixelBufferGetBaseAddressOfPlane(image,0) else { throw CocoaError(.fileReadUnknown) }
            count += 1
            if dark(base.assumingMemoryBound(to: UInt8.self), width: CVPixelBufferGetWidthOfPlane(image,0),
                    height: CVPixelBufferGetHeightOfPlane(image,0), stride: CVPixelBufferGetBytesPerRowOfPlane(image,0)) {
                return CMSampleBufferGetPresentationTimeStamp(sample).seconds
            }
        }
        guard reader.status == .completed, count > 0 else { throw CocoaError(.fileReadUnknown) }
        return nil
    }

    static func inspect(_ url: URL, snapshot: ProjectSnapshot) async -> [String] {
        let asset = AVURLAsset(url: url)
        var notes = [String]()
        do {
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw CocoaError(.fileReadUnknown) }
            let size = try await track.load(.naturalSize)
            let transform = try await track.load(.preferredTransform)
            let canvas = CGRect(origin: .zero, size: size).applying(transform).standardized.size
            if snapshot.canvas.burnInSubtitles {
                let bar = DocumentaryRenderer.letterboxBarHeight(canvasSize: canvas, style: snapshot.documentary)
                for cue in snapshot.subtitles {
                    try Task.checkCancellation()
                    let lines = cue.displayLines(mode: snapshot.subtitleStyle.displayMode)
                    if lines.isEmpty { continue }
                    let image = SubtitleRenderer.positioned(lines: lines, words: cue.words, originalText: cue.text,
                        time: (cue.start+cue.end)/2, cueStart: cue.start, cueEnd: cue.end,
                        style: cue.resolvedStyle(snapshot.subtitleStyle), renderSize: canvas,
                        letterboxBar: bar, placement: cue.placement)
                    guard let image else { notes.append(String(localized: "字幕の位置を判定できませんでした。")); break }
                    if outside(image.extent,canvas) {
                        notes.append(String(localized: "字幕のはみ出し候補：\(MediaTimeText.mmss(cue.start))"))
                        break
                    }
                }
            } else { notes.append(String(localized: "字幕の焼き込みはオフです。")) }
            if let time = try blackFrame(asset, track: track) {
                notes.append(String(localized: "黒いコマの候補：\(MediaTimeText.mmss(time))"))
            }
        } catch { notes.append(String(localized: "映像の検査を完了できませんでした。")) }
        guard !Task.isCancelled else { return [] }
        do {
            final class Box { var peaks = Peaks() }
            let box = Box()
            try await AudioAnalysisPCMReader.stream(url: url, sampleRate: 48000) { box.peaks.feed($0) }
            if let i = box.peaks.first {
                notes.append(String(localized: "音割れの候補：\(MediaTimeText.mmss(Double(i)/48000))"))
            } else if box.peaks.offset == 0 { notes.append(String(localized: "音声を確認できませんでした。")) }
        } catch { notes.append(String(localized: "音声を確認できませんでした。")) }
        return notes.isEmpty ? [String(localized: "今回の検査で候補は見つかりませんでした。")] : notes
    }
}

struct VM2QualityButton: View {
    let urls: [URL]
    let snapshot: ProjectSnapshot
    @State private var showing = false
    @State private var results = [String]()
    @State private var finished = false
    var body: some View {
        Button("納品前の品質チェック") { showing = true }
            .sheet(isPresented: $showing) {
                NavigationStack {
                    List {
                        Text("各動画で最初の候補を種類ごとに表示します。音声はモノラル、映像は各コマの一部、字幕は表示中間の位置で判定します。")
                        ForEach(results.indices, id: \.self) { i in Text(verbatim: results[i]) }
                        if !finished { ProgressView("検査中…") }
                    }
                    .navigationTitle("納品前の品質チェック")
                    .toolbar { Button("閉じる") { showing = false } }
                    .task {
                        results = []
                        finished = false
                        for url in urls {
                            let lines = await VM2Quality.inspect(url, snapshot: snapshot)
                            guard !Task.isCancelled else { return }
                            results.append(([url.lastPathComponent] + lines).joined(separator: "\n"))
                        }
                        finished = true
                    }
                }
            }
    }
}
