import SwiftUI
import AVKit

enum JointScan {
    static func crosses(_ time: Double, words: [SubtitleWord]) -> Bool {
        words.contains { $0.start + 0.035 < time && time < $0.end - 0.035 }
    }

    static func abrupt(_ left: [Float], _ right: [Float]) -> Bool {
        guard left.count >= 80, right.count >= 80 else { return false }
        let a = left.suffix(320).reduce(Float.zero) { $0 + $1 * $1 } / Float(min(320,left.count))
        let b = right.prefix(320).reduce(Float.zero) { $0 + $1 * $1 } / Float(min(320,right.count))
        return b > 0.0025 && b > 25 * a
    }

    static func scan(_ s: ProjectSnapshot) async throws -> (hits: [Hit], skipped: Int) {
        let layout = CompositionBuilder.timelineLayout(for: s)
        let words = s.subtitles.flatMap { $0.words }
        var hits = [Hit]()
        var skipped = 0
        for i in layout.indices.dropFirst() {
            try Task.checkCancellation()
            let time = layout[i].start
            let a = s.clips[i-1], b = s.clips[i]
            guard layout[i-1].end <= time + 0.001 else { skipped += 1; continue }
            if crosses(time, words: words) {
                hits.append(Hit(id: i, time: time, word: true))
                continue
            }
            guard [a,b].allSatisfy({ $0.hasAudio && !$0.isStill && !$0.isMuted && !$0.isReversed &&
                !$0.speedCurve.enabled && $0.audio.volume > 0 }) else { skipped += 1; continue }
            do {
                let left = try await AudioAnalysisPCMReader.readMono(url: a.url, sampleRate: 8000,
                    start: max(a.startTime,a.endTime - 0.08), end: a.endTime)
                try Task.checkCancellation()
                let right = try await AudioAnalysisPCMReader.readMono(url: b.url, sampleRate: 8000,
                    start: b.startTime, end: min(b.endTime,b.startTime + 0.08))
                if left.count < 80 || right.count < 80 { skipped += 1 }
                else if abrupt(left,right) { hits.append(Hit(id: i, time: time, word: false)) }
            } catch { try Task.checkCancellation(); skipped += 1 }
        }
        return (hits,skipped)
    }

    struct Hit: Identifiable {
        let id: Int
        let time: Double
        let word: Bool
    }
}

struct JointReview: View {
    let snapshot: ProjectSnapshot
    let controller: PlayerController
    @Environment(\.dismiss) private var dismiss
    @State private var hits: [JointScan.Hit] = []
    @State private var skipped = 0
    @State private var loading = true
    @State private var playback: Task<Void,Never>?
    @State private var current: Int?
    @State private var initial: Double?

    var body: some View {
        NavigationStack {
            List {
                VideoPlayer(player: controller.player).frame(height: 190).allowsHitTesting(false)
                Text("字幕の単語時刻と素材の音量から候補を探します。自動で修正はしません。")
                if loading { ProgressView() }
                else if hits.isEmpty { Text("確認候補はありません。") }
                if skipped > 0 { Text("判定できなかったつなぎ目：\(skipped)か所") }
                if !hits.isEmpty {
                    Button(current == nil ? String(localized: "連続再生") : String(localized: "停止")) {
                        if current == nil { play(hits) } else { stop() }
                    }
                }
                ForEach(hits) { hit in
                    Button {
                        play([hit])
                    } label: {
                        HStack {
                            Text(verbatim: String(format: "%.2f s", hit.time))
                            Text(hit.word ? String(localized: "単語の途中") : String(localized: "音の急な始まり"))
                            if current == hit.id { Image(systemName: "speaker.wave.2") }
                        }
                    }
                }
            }
            .navigationTitle("つなぎ目を確認")
            .toolbar { Button("閉じる") { dismiss() } }
            .task {
                initial = controller.currentTime
                if let result = try? await JointScan.scan(snapshot), !Task.isCancelled {
                    hits = result.hits
                    skipped = result.skipped
                }
                loading = false
            }
            .onDisappear { stop(); if let initial { controller.seek(to: initial) } }
        }
    }

    private func stop() {
        playback?.cancel()
        playback = nil
        controller.pause()
        current = nil
    }

    private func play(_ sequence: [JointScan.Hit]) {
        stop()
        playback = Task { @MainActor in
            for hit in sequence {
                guard !Task.isCancelled else { return }
                current = hit.id
                let start = max(0,hit.time - 1.2)
                controller.pause()
                let ok = await controller.player.seek(to: CMTime(seconds: start, preferredTimescale: 600),
                                                      toleranceBefore: .zero, toleranceAfter: .zero)
                guard !Task.isCancelled else { return }
                if !ok { break }
                controller.play()
                for _ in 0..<100 {
                    try? await Task.sleep(nanoseconds: 40_000_000)
                    guard !Task.isCancelled else { return }
                    if controller.player.currentTime().seconds >= hit.time + 1.2 || !controller.isPlaying { break }
                }
                controller.pause()
            }
            current = nil
        }
    }
}
