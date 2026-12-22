import SwiftUI

enum VM4VoiceMeasure {
    static func selected(_ energy: [Double], start: Double, runs: [ClosedRange<Double>]) -> [Double] {
        let sorted = runs.sorted { $0.lowerBound < $1.lowerBound }
        var j = 0
        var kept = [Double]()
        for (i, e) in energy.enumerated() {
            let t = start + (Double(i) + 0.5) / 10
            while j < sorted.count && sorted[j].upperBound < t { j += 1 }
            if j == sorted.count { break }
            if sorted[j].contains(t) { kept.append(e) }
        }
        return kept
    }

    static func volume(_ m: LoudnessMeasurement, gain: Float) -> Float? {
        guard gain.isFinite, gain > 0, m.isValid, m.peakDBFS.isFinite else { return nil }
        return min(2, LoudnessAnalyzer.normalizationGain(for: m, targetLUFS: -18) / gain)
    }

    static func analyze(_ s: ProjectSnapshot, progress: @MainActor @Sendable (Int) -> Void) async throws -> [UUID: Float] {
        var result = [UUID: Float]()
        for (index, clip) in s.clips.enumerated() {
            try Task.checkCancellation()
            await progress(index + 1)
            guard clip.hasAudio, !clip.isMuted, clip.audio.volume > 0, !clip.isStill, clip.trimmedDuration >= 0.4 else { continue }
            var single = s
            single.clips = [clip]
            try await HighlightAnalyzer.ensureVoiceRuns(snapshot: single, progress: nil)
            guard HighlightAnalyzer.hasVoiceAnalysis(for: clip) else { continue }
            let speech = HighlightAnalyzer.voiceRuns(for: clip.id)
            guard !speech.isEmpty,
                  let m = try? await LoudnessAnalyzer.measure(url: clip.url, start: clip.startTime, end: clip.endTime, speech: speech),
                  let v = volume(m, gain: clip.audio.gain) else { continue }
            result[clip.id] = v
        }
        try Task.checkCancellation()
        return result
    }
}

struct VM4VoiceButton: View {
    @Bindable var project: EditorProject
    @State private var work: Task<Void, Never>?
    @State private var position = 0
    @State private var note = ""
    @State private var prior = [Clip]()
    @State private var applied = [Clip]()
    @State private var generation = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: VM.Space.s) {
            if work != nil {
                ProgressView("声を測定中：\(position) / \(project.clips.count)")
                    .font(VM.Font.body.monospacedDigit())
                    .tint(VM.Palette.robot)
                Text("このパネルを閉じると測定は止まります。")
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.textSecondary)
                EditorPillButton(title: String(localized: "キャンセル"), systemImage: "xmark") { stop() }
            } else {
                EditorPillButton(title: String(localized: "場面ごとの声の音量をそろえる"), systemImage: "waveform") { run() }
                if !prior.isEmpty && project.clips == applied {
                    EditorPillButton(title: String(localized: "調整前の音量に戻す"), systemImage: "arrow.uturn.backward") {
                        for i in prior.indices { project.clips[i].audio.volume = prior[i].audio.volume }
                        prior = []
                        applied = []
                        note = ""
                    }
                }
            }
            if !note.isEmpty {
                Text(note)
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.textPrimary)
            }
        }
        .onDisappear { stop() }
    }

    private func stop() {
        generation = UUID()
        work?.cancel()
        work = nil
    }

    private func run() {
        let s = project.snapshot()
        let restore = project.restoreCount
        let token = UUID()
        generation = token
        position = 0
        note = ""
        work = Task { @MainActor in
            defer { if generation == token { work = nil } }
            guard let values = try? await VM4VoiceMeasure.analyze(s, progress: { i in
                if generation == token { position = i }
            }) else {
                if !Task.isCancelled && generation == token {
                    note = String(localized: "声を測定できませんでした。元の動画を再生できるか確認して、もう一度お試しください。")
                }
                return
            }
            guard !Task.isCancelled, generation == token else { return }
            guard restore == project.restoreCount, project.clips == s.clips else {
                note = String(localized: "編集中の変更を優先し、音量調整を中止しました。")
                return
            }
            guard values.count > 1 else {
                note = String(localized: "声を測れる動画が2本以上必要です。ミュートと音量を確認してください。写真と0.4秒未満の動画は対象外です。")
                return
            }
            var next = s.clips
            var count = 0
            for i in next.indices {
                if let v = values[next[i].id], abs(v - next[i].audio.volume) > 0.001 {
                    next[i].audio.volume = v
                    count += 1
                }
            }
            if count > 0 {
                prior = s.clips
                project.clips = next
                applied = next
            }
            note = String(localized: "声を測れた\(values.count)本のうち\(count)本の音量を調整しました。")
        }
    }
}
