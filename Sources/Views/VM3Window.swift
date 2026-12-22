import SwiftUI

struct VM3Window: Equatable {
    var active = false
    var lower = 0.0
    var upper = 1.0
    static func supports(_ clip: Clip) -> Bool {
        !clip.isStill && !clip.showsReversed && !clip.speedCurve.enabled && clip.outputDuration >= 2
    }
    func offsets(_ length: Double) -> ClosedRange<Double> {
        active ? (min(lower,upper) * length)...(max(lower,upper) * length) : 0...length
    }
    func duration(_ length: Double) -> Double {
        let slice = offsets(length)
        return slice.upperBound - slice.lowerBound
    }
    func previewOffset(length: Double, end: Bool) -> Double {
        let slice = offsets(length)
        return end ? max(slice.lowerBound, slice.upperBound - 1.0 / 30) : slice.lowerBound
    }
    static func shift(_ cue: SubtitleCue, from: Double, to: Double) -> SubtitleCue? {
        guard cue.end > from, cue.start < to else { return nil }
        var c = cue
        c.start = max(0, cue.start - from)
        c.end = min(to, cue.end) - from
        c.words = cue.words.compactMap { word in
            guard word.end > from, word.start < to else { return nil }
            var w = word
            w.start = max(0, word.start - from)
            w.end = min(to, word.end) - from
            return w
        }
        return c
    }
}

struct VM3WindowControls: View {
    @Binding var window: VM3Window
    let clip: Clip
    let seek: (Double) -> Void
    private var seconds: Double { clip.outputDuration }
    @State private var preview: Double?
    @State private var pending: Double?
    var body: some View {
        VStack(alignment: .leading, spacing: VM.Space.s) {
            Toggle("このクリップの一部だけを編集", isOn: $window.active)
                .font(VM.Font.body.weight(.semibold))
                .foregroundStyle(VM.Palette.textPrimary)
            if window.active {
                SceneThumbnail(clip: clip, time: clip.shownSourceTime(atOutputOffset: preview ?? window.offsets(seconds).lowerBound))
                    .frame(width: 144, height: 90)
                    .task(id: pending) {
                        guard let pending else { return }
                        try? await Task.sleep(nanoseconds: 80_000_000)
                        guard !Task.isCancelled else { return }
                        preview = pending
                        seek(pending)
                    }
                Text("開始 \(window.lower * seconds, specifier: "%.1f")秒")
                    .font(VM.Font.time)
                    .foregroundStyle(VM.Palette.textPrimary)
                Slider(value: $window.lower, in: 0...1)
                    .onChange(of: window.lower) { _, v in
                        if v > window.upper - 1 / seconds { window.lower = window.upper - 1 / seconds }
                        pending = window.previewOffset(length: seconds, end: false)
                    }
                Text("終了 \(window.upper * seconds, specifier: "%.1f")秒")
                    .font(VM.Font.time)
                    .foregroundStyle(VM.Palette.textPrimary)
                Slider(value: $window.upper, in: 0...1)
                    .onChange(of: window.upper) { _, v in
                        if v < window.lower + 1 / seconds { window.upper = window.lower + 1 / seconds }
                        pending = window.previewOffset(length: seconds, end: true)
                    }
            }
        }
        .tint(VM.Palette.accent)
    }
}
