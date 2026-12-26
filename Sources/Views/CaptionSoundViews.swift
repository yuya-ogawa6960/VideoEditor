import SwiftUI

// =====================================================================
// 字幕・テロップが「出るときの音」を選ぶ行と、「ぷっくり」の縁と光の色を選ぶ行。
// 字幕のデザイン(EditorSubtitleStylePanel)、字幕の画面の「デザイン」、テロップの「アニメーション」で同じものを使う。
// =====================================================================

/// 出るときの音。押すとその音を鳴らして聞かせる
struct CaptionSoundRow: View {
    @Binding var sound: CaptionSound?
    /// 単語ごとに描くデザインを選んでいる(1 文字ずつは出せない)
    var wordByWord = false

    @State private var preview = SoundEffectPreviewPlayer()

    private var volume: Binding<Float> {
        Binding(get: { sound?.volume ?? CaptionSound.defaultVolume },
                set: { sound?.volume = $0 })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("出るときの音")
                .font(.caption)
                .foregroundStyle(.secondary)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: VM.Space.s) {
                        EditorChip(title: String(localized: "なし"), isSelected: sound == nil) {
                            preview.stop()
                            sound = nil
                        }
                        ForEach(CaptionSound.Kind.allCases) { kind in
                            EditorChip(title: kind.displayName, isSelected: sound?.kind == kind) {
                                sound = CaptionSound(kind: kind, volume: sound?.volume ?? CaptionSound.defaultVolume)
                                listen()
                            }
                            .id(kind)
                        }
                    }
                    .padding(.horizontal, 2)
                    // チップの押せる範囲(上下に 7pt 広い)が、横スクロールの枠で切れないように
                    .padding(.vertical, 7)
                }
                .padding(.vertical, -3)
                // 選んである音が右の外に隠れていると、何も選んでいないように見える。開いたときに見える所まで動かす
                .task { if let kind = sound?.kind { proxy.scrollTo(kind, anchor: .center) } }
            }

            if sound?.kind == .letters {
                Text(wordByWord
                     ? String(localized: "カラオケ・ポップ・マーカーでは、字幕ごとに1回鳴ります")
                     : String(localized: "文字が1つずつ出て、音も一緒に鳴ります"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if sound != nil {
                EditorSliderRow(title: String(localized: "音の大きさ"),
                                value: volume,
                                range: 0.1...1,
                                display: "\(Int((volume.wrappedValue * 100).rounded()))%",
                                onEditingChanged: { editing in if !editing { listen() } })
            }
        }
        .onDisappear { preview.stop() }
    }

    /// 選んだ音を、選んだ大きさで聞かせる
    private func listen() {
        guard let sound, let url = sound.kind.url else { return }
        _ = preview.play(url: url, id: sound.kind.rawValue, volume: sound.volume)
    }
}

/// 「ぷっくり」の縁と光の色。よく使う淡い色と、好きな色
struct PuffyToneRow: View {
    @Binding var colorHex: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("縁と光の色")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 0) {
                ForEach(PuffyCaption.tones) { tone in
                    let isSelected = colorHex.uppercased() == tone.hex
                    Button {
                        EditorHaptics.tap()
                        colorHex = tone.hex
                    } label: {
                        Circle()
                            .fill(EditorColorHex.color(tone.hex))
                            .frame(width: 28, height: 28)
                            .overlay(Circle().stroke(VM.Palette.ink.opacity(0.5), lineWidth: 1))
                            // 選んでいる印はアプリ共通(白い 2pt の輪)
                            .overlay(
                                Circle()
                                    .strokeBorder(VM.Palette.ink, lineWidth: 2)
                                    .padding(-4)
                                    .opacity(isSelected ? 1 : 0)
                            )
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tone.name)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
                ColorPicker("", selection: EditorColorHex.binding($colorHex), supportsOpacity: false)
                    .labelsHidden()
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                    .accessibilityLabel(String(localized: "好きな色"))
            }
        }
    }
}
