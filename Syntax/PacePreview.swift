import SwiftUI
import AVKit

enum PaceSample {
    static func ranges(_ kept: [(start: Double, end: Double)], start: Double, end: Double) -> [Range<Double>] {
        let limit = min(end, start + 30)
        return kept.compactMap {
            let a = max(start, $0.start), b = min(limit, $0.end)
            return b - a > 0.001 ? a..<b : nil
        }
    }
}

struct PacePreview: View {
    let snapshot: ProjectSnapshot
    let only: UUID?
    let apply: (SilenceCutPace) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var pace = SilenceCutPace.normal
    @State private var preview = AVPlayer()
    @State private var ready: SilenceCutPace?
    @State private var failed = false
    @State private var seconds = ""
    @State private var active = true

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    Text("対象の先頭クリップから最大30秒を試します。元の映像と音声だけを再生します。")
                    Text("速度を変更した素材も、試し再生と秒数の表示は等速です。").font(.caption)
                    Picker("無音カット", selection: $pace) {
                        ForEach(SilenceCutPace.allCases) { p in Text(p.title).tag(p) }
                    }.pickerStyle(.segmented)
                    VideoPlayer(player: preview).frame(height: 240)
                    if failed { Text("試し再生できませんでした。") }
                    else if ready != pace { ProgressView() }
                    else { Text(verbatim: seconds) }
                    Button(only == nil ? String(localized: "全体にこの切り方を適用") : String(localized: "このクリップに適用")) {
                        active = false
                        preview.pause()
                        dismiss()
                        apply(pace)
                    }.buttonStyle(VMPrimaryButtonStyle()).disabled(ready != pace || !active)
                }.padding()
            }
            .vmListBackground()
            .navigationTitle("切り方を試す")
            .toolbar { Button("キャンセル") { dismiss() } }
            .onAppear {
                if let id = snapshot.autoEditReport?.recipe?.patternID,
                   let raw = UserDefaults.standard.string(forKey: "vm.pace." + id.uuidString),
                   let saved = SilenceCutPace(rawValue: raw) { pace = saved }
            }
            .task(id: pace) { await prepare(pace) }
            .onDisappear { active = false; preview.pause(); preview.replaceCurrentItem(with: nil) }
        }
    }

    @MainActor private func prepare(_ selected: SilenceCutPace) async {
        ready = nil
        failed = false
        preview.pause()
        preview.replaceCurrentItem(with: nil)
        guard var clip = snapshot.clips.first(where: {
            (only == nil || only == $0.id) && $0.hasAudio && !$0.isMuted && !$0.isStill &&
            !$0.isReversed && !$0.speedCurve.enabled
        }) else { failed = true; return }
        clip.endTime = min(clip.endTime, clip.startTime + 30)
        do {
            let kept = try await AudioAnalysis.keptRanges(for: clip, minimumDuration: selected.minimumDuration,
                                                         padding: selected.padding, minimumKeep: selected.minimumKeep)
            let cuts = PaceSample.ranges(kept, start: clip.startTime, end: clip.endTime)
            let asset = AVURLAsset(url: clip.url)
            let movie = AVMutableComposition()
            guard let source = try await asset.loadTracks(withMediaType: .video).first,
                  let sound = try await asset.loadTracks(withMediaType: .audio).first,
                  let video = movie.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
                  let audio = movie.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw CocoaError(.fileReadCorruptFile) }
            video.preferredTransform = try await source.load(.preferredTransform)
            var cursor = CMTime.zero
            for cut in cuts {
                try Task.checkCancellation()
                let range = CMTimeRange(start: CMTime(seconds: cut.lowerBound, preferredTimescale: 60000),
                                        end: CMTime(seconds: cut.upperBound, preferredTimescale: 60000))
                try video.insertTimeRange(range, of: source, at: cursor)
                try audio.insertTimeRange(range, of: sound, at: cursor)
                cursor = CMTimeAdd(cursor, range.duration)
            }
            guard !Task.isCancelled, active, selected == pace else { return }
            guard cursor.seconds > 0 else { failed = true; return }
            seconds = String(localized: "\(String(format: "%.1f", clip.endTime - clip.startTime))秒 → \(String(format: "%.1f", cursor.seconds))秒")
            preview.replaceCurrentItem(with: AVPlayerItem(asset: movie))
            ready = selected
            preview.play()
        } catch {
            if !Task.isCancelled && selected == pace { failed = true }
        }
    }
}
