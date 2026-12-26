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

    static func scan(_ s: ProjectSnapshot, progress: @MainActor @Sendable (Int, [Hit], Int) -> Void) async throws -> (hits: [Hit], skipped: Int) {
        let layout = CompositionBuilder.timelineLayout(for: s)
        let words = s.subtitles.flatMap { $0.words }
        var hits = [Hit]()
        var skipped = 0
        for i in layout.indices.dropFirst() {
            try Task.checkCancellation()
            if i == 1 || i % 5 == 0 { await progress(i - 1, hits, skipped) }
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
    @State private var checked = 0
    @State private var loading = true
    @State private var playback: Task<Void,Never>?
    @State private var current: Int?
    @State private var initial: Double?

    var body: some View {
        NavigationStack {
            List {

                Text("字幕の単語時刻と素材の音量から候補を探します。自動で修正はしません。")
                if loading {
                    ProgressView(value: Double(checked), total: Double(max(1, snapshot.clips.count - 1))) {
                        Text("確認済み：\(checked) / \(max(0, snapshot.clips.count - 1))か所")
                    }
                }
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
            .vmListBackground()
            .navigationTitle("つなぎ目を確認")
            .toolbar { Button("閉じる") { dismiss() } }
            .task {
                initial = controller.currentTime
                controller.stopLoop()
                let scan = try? await JointScan.scan(snapshot) { count, found, unavailable in
                    guard !Task.isCancelled else { return }
                    checked = count
                    hits = found
                    skipped = unavailable
                }
                if let result = scan, !Task.isCancelled {
                    hits = result.hits
                    skipped = result.skipped
                }
                loading = false
            }
            .onDisappear { stop(); if let initial { controller.seek(to: initial) } }
        }
        .presentationDetents([.fraction(0.38), .medium])
        .presentationCompactAdaptation(.none)
        .presentationDragIndicator(.visible)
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
                controller.seek(to: start)
                guard !Task.isCancelled else { return }
                controller.play()
                for _ in 0..<100 {
                    try? await Task.sleep(nanoseconds: 40_000_000)
                    guard !Task.isCancelled else { return }
                    if controller.currentTime >= hit.time + 1.2 || !controller.isPlaying { break }
                }
                controller.pause()
            }
            current = nil
        }
    }
}
