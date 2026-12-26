import SwiftUI

// 「BGM・音量」の「泡の音」。BGM のうしろで、動画の最後までずっと流す(SoundBed.swift)。

struct SoundBedSection: View {
    @Bindable var project: EditorProject
    /// 聞いてみる前に、曲の試聴を止める
    var onListen: () -> Void = {}

    @State private var preview = SoundEffectPreviewPlayer()

    var body: some View {
        Section {
            Toggle("泡の音をずっと流す", isOn: isOn)
                .tint(VM.Palette.accent)
            if let bed = project.audio.bed {
                volumeRow(bed)
                listenButton(bed)
            }
        } header: {
            Text("泡の音")
        } footer: {
            Text("ぽこぽこという音が、動画の最後まで曲のうしろで鳴ります。BGM が無くても使えます")
        }
        .onDisappear { preview.stop() }
    }

    private var isOn: Binding<Bool> {
        Binding(get: { project.audio.bed != nil },
                set: { newValue in
                    preview.stop()
                    project.audio.bed = newValue ? SoundBed() : nil
                })
    }

    private var volume: Binding<Float> {
        Binding(get: { project.audio.bed?.volume ?? SoundBed.defaultVolume },
                set: { project.audio.bed?.volume = $0 })
    }

    private func volumeRow(_ bed: SoundBed) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("泡の音の音量")
                Spacer()
                Text(verbatim: "\(Int((bed.volume * 100).rounded()))%")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(VM.Palette.textSecondary)
            }
            Slider(value: volume, in: 0...1) { editing in
                // 聞いている途中で大きさを変えたら、新しい大きさで聞き直せるように止める
                if editing { preview.stop() }
            }
            .accessibilityLabel("泡の音の音量")
        }
    }

    private func listenButton(_ bed: SoundBed) -> some View {
        let isPlaying = preview.playingID != nil
        return Button {
            if isPlaying {
                preview.stop()
            } else if let url = bed.kind.url {
                onListen()
                _ = preview.play(url: url, id: bed.kind.soundID, volume: bed.volume)
            }
        } label: {
            Label(isPlaying ? "止める" : "試聴", systemImage: isPlaying ? "stop.fill" : "play.fill")
        }
    }
}
