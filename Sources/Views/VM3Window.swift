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
    let seconds: Double
    var body: some View {
        VStack(alignment: .leading) {
            Toggle("このクリップの一部だけを編集", isOn: $window.active)
            if window.active {
                Text("開始 \(window.lower * seconds, specifier: "%.1f")秒")
                Slider(value: $window.lower, in: 0...1)
                    .onChange(of: window.lower) { _, v in
                        if v > window.upper - 1 / seconds { window.lower = window.upper - 1 / seconds }
                    }
                Text("終了 \(window.upper * seconds, specifier: "%.1f")秒")
                Slider(value: $window.upper, in: 0...1)
                    .onChange(of: window.upper) { _, v in
                        if v < window.lower + 1 / seconds { window.upper = window.lower + 1 / seconds }
                    }
            }
        }
    }
}
