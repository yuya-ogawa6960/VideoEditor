import SwiftUI

struct VM4SeriesSettings: View {
    @Binding var enabled: Bool
    @Binding var language: TranscriptionLanguage

    nonisolated static func warn(enabled: Bool, count: Int, partial: Bool) -> Bool {
        enabled && (partial || count == 0)
    }

    var body: some View {
        Toggle("シリーズに自動字幕を付ける", isOn: $enabled)
            .tint(VM.Palette.accent)
            .listRowBackground(VM.Palette.surface)
        if enabled {
            Picker("話す言語", selection: $language) {
                ForEach(TranscriptionLanguage.allCases) { item in
                    Text(item.displayName).tag(item)
                }
            }
            .listRowBackground(VM.Palette.surface)
            Text("端末内の音声認識を使います。ポイントは使いません。字幕ができるまで1本ずつ待ちます。認識できない場合も動画の編集を続けます。")
                .font(VM.Font.caption)
                .foregroundStyle(VM.Palette.textSecondary)
                .listRowBackground(VM.Palette.surface)
        }
    }
}
