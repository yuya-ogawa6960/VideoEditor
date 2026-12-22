import SwiftUI
import AVFoundation
import CoreImage

enum VM2Quality {
    // 企業確認用は元の設定にかかわらず、書き出し時だけ字幕を焼き込む。
    static func inspectionSnapshot(_ original: ProjectSnapshot, urls: [URL],
                                   outputURLs: [URL], source: ExportSource?) -> ProjectSnapshot {
        guard let source, source.isReviewCopy, !urls.isEmpty, urls == outputURLs,
              source.snapshot == original else { return original }
        var copy = original
        copy.canvas.burnInSubtitles = true
        return copy
    }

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

    struct BlackCandidates {
        private(set) var times = [Double]()
        private var lastDark: Double?
        var full: Bool { times.count >= 5 }

        mutating func record(_ time: Double) {
            guard !full, time.isFinite, time >= 0 else { return }
            if let previous = lastDark, time < previous { return }
            defer { lastDark = time }
            if let previous = lastDark, time - previous < 1 { return }
            times.append(time)
        }
    }

    static func percent(_ time: Double, duration: Double) -> Int? {
        guard time.isFinite, duration.isFinite, duration > 0 else { return nil }
        return Int(min(99, max(0, time / duration * 100)))
    }

    static func blackFrames(_ asset: AVAsset, track: AVAssetTrack,
                            progress: @MainActor @Sendable (Int) -> Void) async throws -> [Double] {
        let duration = (try? await asset.load(.duration))?.seconds ?? 0
        var hits = BlackCandidates()
        var reported = -1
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
            let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            if let value = percent(time, duration: duration), value > reported {
                reported = value
                await progress(value)
                try Task.checkCancellation()
            }
            guard let image = CMSampleBufferGetImageBuffer(sample),
                  CVPixelBufferGetPlaneCount(image) >= 1,
                  CVPixelBufferLockBaseAddress(image,.readOnly) == kCVReturnSuccess
            else { throw CocoaError(.fileReadUnknown) }
            defer { CVPixelBufferUnlockBaseAddress(image,.readOnly) }
            guard let base = CVPixelBufferGetBaseAddressOfPlane(image,0) else { throw CocoaError(.fileReadUnknown) }
            count += 1
            if dark(base.assumingMemoryBound(to: UInt8.self), width: CVPixelBufferGetWidthOfPlane(image,0),
                    height: CVPixelBufferGetHeightOfPlane(image,0), stride: CVPixelBufferGetBytesPerRowOfPlane(image,0)) {
                hits.record(time)
                if hits.full { return hits.times }
            }
        }
        guard reader.status == .completed, count > 0 else { throw CocoaError(.fileReadUnknown) }
        return hits.times
    }

    static func inspect(_ url: URL, snapshot: ProjectSnapshot,
                        progress: @MainActor @Sendable (Int) -> Void = { _ in }) async -> [String] {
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
                    let style = cue.resolvedStyle(snapshot.subtitleStyle)
                    let lines = cue.displayLines(mode: style.displayMode)
                    if lines.isEmpty { continue }
                    let image = SubtitleRenderer.positioned(lines: lines, words: cue.words, originalText: cue.text,
                        time: (cue.start+cue.end)/2, cueStart: cue.start, cueEnd: cue.end,
                        style: style, renderSize: canvas,
                        letterboxBar: bar, placement: cue.placement)
                    guard let image else { notes.append(String(localized: "字幕の位置を判定できませんでした。")); break }
                    if outside(image.extent,canvas) {
                        notes.append(String(localized: "字幕のはみ出し候補：\(MediaTimeText.mmss(cue.start))"))
                        break
                    }
                }
            } else { notes.append(String(localized: "字幕の焼き込みはオフです。")) }
            for time in try await blackFrames(asset, track: track, progress: progress) {
                notes.append(String(localized: "黒いコマの候補：\(MediaTimeText.mmss(time))"))
            }
        } catch { notes.append(String(localized: "映像の検査を完了できませんでした。")) }
        guard !Task.isCancelled else { return [] }
        await progress(100)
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
    @State private var percent = -1
    @State private var fileNumber = 1
    var body: some View {
        Button("納品前の品質チェック") { showing = true }
            .sheet(isPresented: $showing) {
                NavigationStack {
                    List {
                        Text("動画ごとに黒いコマは1秒以上離れた候補を最大5件、音割れと字幕はそれぞれ最初の候補を表示します。音声はモノラル、映像は各コマの一部、字幕は表示中間の位置で判定します。")
                            .font(VM.Font.caption)
                            .foregroundStyle(VM.Palette.textSecondary)
                            .listRowBackground(VM.Palette.surface)
                        ForEach(results.indices, id: \.self) { i in
                            Text(verbatim: results[i])
                                .font(VM.Font.body)
                                .foregroundStyle(VM.Palette.textPrimary)
                        }
                        .listRowBackground(VM.Palette.surface)
                        if !finished {
                            if urls.count > 1 {
                                Text(verbatim: "\(fileNumber) / \(urls.count)")
                                    .font(VM.Font.time)
                                    .foregroundStyle(VM.Palette.textSecondary)
                                    .listRowBackground(VM.Palette.surface)
                            }
                            Group {
                                if percent == 100 {
                                    ProgressView("音声を検査中…")
                                } else if percent >= 0 {
                                    ProgressView(value: Double(percent), total: 100) {
                                        Text("映像を検査中…")
                                    } currentValueLabel: {
                                        Text(verbatim: "\(percent)%")
                                            .font(VM.Font.time)
                                    }
                                } else {
                                    ProgressView("検査中…")
                                }
                            }
                            .tint(VM.Palette.robot)
                            .listRowBackground(VM.Palette.surface)
                        }
                    }
                    .scrollContentBackground(.hidden)
                    .vmScreenBackground()
                    .tint(VM.Palette.accent)
                    .navigationTitle("納品前の品質チェック")
                    .toolbarBackground(VM.Palette.background, for: .navigationBar)
                    .toolbar { Button("閉じる") { showing = false } }
                    .task {
                        results = []
                        finished = false
                        let exporter = ExportManager.shared
                        let inspection = VM2Quality.inspectionSnapshot(snapshot, urls: urls,
                            outputURLs: exporter.lastRunOutputURLs, source: exporter.resultSource)
                        for (index, url) in urls.enumerated() {
                            guard !Task.isCancelled else { return }
                            fileNumber = index + 1
                            percent = -1
                            let lines = await VM2Quality.inspect(url, snapshot: inspection) { value in
                                if !Task.isCancelled { percent = value }
                            }
                            guard !Task.isCancelled else { return }
                            results.append(([url.lastPathComponent] + lines).joined(separator: "\n"))
                        }
                        finished = true
                    }
                }
            }
    }
}
